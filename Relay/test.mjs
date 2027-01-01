import test from 'node:test'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import assert from 'node:assert/strict'
import { once } from 'node:events'
import { relay, allowed, relayKey } from './server.mjs'
import { configured, fragment, generate, imageModel, model, wantsImage, webProfile } from './provider.mjs'
import { gameShell } from './game.mjs'
import { image } from './fixture.mjs'
import { solid, validateSolid } from './solid.mjs'

const host = { address: '127.0.0.1', netmask: '255.0.0.0' }
async function setup(t, render = async () => '<b>demo</b>') {
  const server = relay(host, render)
  server.listen(0, host.address)
  await once(server, 'listening')
  t.after(() => server.close())
  const url = 'http://127.0.0.1:' + server.address().port
  return (body = {prompt:'test'}, extra = {}, path = '/layer') => fetch(url + path, {
    method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Playlayer': '1', ...extra },
    body: JSON.stringify(body)
  })
}

test('only private addresses on the chosen subnet', () => {
  const lan = {address:'192.168.19.33',netmask:'255.255.255.0'}
  for (const ip of ['127.0.0.1','192.168.20.1','8.8.8.8','::1','0.0.0.0']) assert.equal(allowed(ip, lan), false)
  assert.equal(allowed('192.168.19.9', lan), true)
  assert.equal(allowed('192.168.19.9', host), false)
  assert.equal(allowed('8.8.8.8', {address:'8.8.8.8',netmask:'255.255.255.0'}), false)
})

test('rejects browser contexts, unrelated paths, oversized and additional data', async t => {
  const request = await setup(t)
  assert.equal((await request(undefined, { Origin:'https://invalid.example' })).status, 403)
  assert.equal((await request(undefined, {'X-Playlayer':'0'})).status, 403)
  assert.equal((await request(undefined, {'Content-Type':'text/plain'})).status, 415)
  assert.equal((await request(undefined, {}, '/files')).status, 404)
  for (const bad of [{prompt:' '}, {prompt:'hello', camera:'x'}, {}, {prompt:'x'.repeat(361)}])
    assert.equal((await request(bad)).status, 400)
  assert.equal((await request({prompt:'x'.repeat(3000)})).status, 413)
})

test('one in flight and five requests per minute', async t => {
  const started = Promise.withResolvers(), done = Promise.withResolvers()
  const request = await setup(t, async () => { started.resolve(); await done.promise; return '<div>ok</div>' })
  const first = request()
  await started.promise
  assert.equal((await request()).status, 429)
  done.resolve()
  assert.equal((await (await first).json()).html, '<div>ok</div>')
  for (let i=0; i<4; i++) assert.equal((await request()).status, 200)
  assert.equal((await request()).status, 429)
})

test('generated wrappers and failure responses', async t => {
  assert.equal(fragment('```html\n<html><body><b>demo</b></body></html>\n```'),'<b>demo</b>')
  for(const value of ['text','<iframe>','<link>','<script>fetch(1)</script>', '<b>'+'x'.repeat(16384)+'</b>'])
    assert.throws(() => fragment(value))
  const request = await setup(t, async () => { throw Error('private mock failure') })
  const res = await request()
  assert.equal(res.status, 503)
  assert.deepEqual(await res.json(), {error:'Unavailable'})
})

test('uses the dedicated Mac environment and makes one request per prompt', async t => {
  const previous = process.env.PLAYLAYER_OPENAI_API_KEY
  t.after(() => {
    if (previous === undefined) delete process.env.PLAYLAYER_OPENAI_API_KEY
    else process.env.PLAYLAYER_OPENAI_API_KEY = previous
  })
  delete process.env.PLAYLAYER_OPENAI_API_KEY
  const requests = []
  const markup = '<script>playScene(scene => scene.add(new THREE.Mesh()))</script>'
  const jpeg = Buffer.from([255, 216, 255, 219, 255, 217])
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    const body = JSON.parse(options.body)
    requests.push({ url, body })
    assert.ok(options.headers.Authorization === 'Bearer fixture')
    assert.equal(options.redirect, 'error')
    if (url.endsWith('/images/generations')) {
      const bytes = body.prompt.includes('invalid') ? Buffer.from('invalid') : jpeg
      return Response.json({data:[{b64_json: bytes.toString('base64')}]})
    }
    return Response.json({status:'completed',output:[{type:'message',content:[{type:'output_text',text:markup}]}]})
  })
  const signal = new AbortController().signal
  assert.equal(configured(), false)
  await assert.rejects(generate('a scene', signal), /Key unavailable/)
  assert.equal(requests.length, 0)
  process.env.PLAYLAYER_OPENAI_API_KEY = 'fixture'
  const scene = 'a spinning Three.js planet at dusk'
  assert.equal(await generate(scene, signal), markup)
  assert.equal(requests[0].body.model, 'gpt-6-sol')
  assert.equal(requests[0].body.text.verbosity, 'low')
  assert.equal(requests[0].body.store, false)
  assert.equal(requests[0].body.input, scene)
  assert.equal(requests[0].body.reasoning.effort, 'low')
  const photo = 'a photograph of the coast at dusk'
  assert.deepEqual(await generate(photo, signal), jpeg)
  assert.equal(requests.length, 2)
  assert.equal(requests[1].body.model, imageModel)
  assert.equal(requests[1].body.prompt, photo)
  assert.equal(requests[1].body.output_format, 'jpeg')
  await assert.rejects(generate('an invalid photo', signal), /Unsupported display/)
  assert.equal(wantsImage('an interactive image gallery'), false)
  assert.equal(wantsImage('a photograph of a clock tower'), true)
  assert.equal(wantsImage('a photo clock widget'), false)
  assert.equal(wantsImage('a picture of a fox'), true)
})

test('routes matching boards, arcade games, stills, interactive scenes and edits', () => {
  for (const prompt of ['a simple text mini game for matching blocks', 'a block matching game', 'match the tiles', 'text-based quiz game', 'tic tac toe']) {
    const style = webProfile(prompt)
    assert.ok(style.game && !style.useShell && style.interactive)
    assert.equal(wantsImage(prompt), false)
  }
  for (const prompt of ['an image of a shadow thing', 'a shadowy figure in the mist', 'a silhouette of a cat'])
    assert.equal(wantsImage(prompt), true)
  for (const prompt of ['interactive shadow picture', 'a rotating 3D scene of a shadow figure', 'a 3D model of a photograph', 'iframe with an interactive photo']) {
    assert.equal(wantsImage(prompt), false)
  }
  assert.equal(webProfile('make it gold', {html:'<script>playScene(start)</script>'}).three, true)
  assert.equal(webProfile('a 3D game').useShell, false)
})

test('returns useful responses for an unfinished display or timeout', async t => {
  const request = await setup(t, async prompt => {
    if (prompt === 'slow') throw new DOMException('deadline', 'TimeoutError')
    throw Error('Output limit')
  })
  assert.equal((await request({prompt:'slow'})).status, 504)
  assert.equal((await request({prompt:'unfinished'})).status, 422)
})

test('uses Sol for all web layers and preserves distinct output budgets', async t => {
  assert.equal(model, 'gpt-6-sol')
  assert.equal(webProfile('A violet sunset').maxTokens, 2200)
  for (const prompt of ['a rotating 3D planet', 'make this interactive', 'tap to add stars', 'an animated aquarium']) {
    assert.equal(webProfile(prompt).maxTokens, 4000)
    assert.equal(webProfile(prompt).useShell, false)
  }
  for (const prompt of ['pinball', 'a playable space shooter', 'a puzzle game']) {
    assert.equal(webProfile(prompt).useShell, true)
  }
  assert.equal(webProfile('a 3D racing game').useShell, false)
  assert.equal(webProfile('slow it down', {html:'<script>playScene(show)</script>'}).maxTokens, 4000)
  assert.equal(webProfile('add lives', {html:'<button>Replay</button>'}).game, true)
  const request = await setup(t)
  assert.equal((await (await request({prompt:'a pinball game'})).json()).model, model)
  assert.equal((await (await request({prompt:'a sunset'})).json()).model, model)
})

test('game code stays in the frame and edits reuse one copy of the controls', async t => {
  const previous = process.env.PLAYLAYER_OPENAI_API_KEY
  process.env.PLAYLAYER_OPENAI_API_KEY = 'fixture'
  t.after(() => {
    if (previous === undefined) delete process.env.PLAYLAYER_OPENAI_API_KEY
    else process.env.PLAYLAYER_OPENAI_API_KEY = previous
  })
  const calls = []
  let reply = '<script>playGame("Tap","Tap once",({finish})=>({frame(){},down(){finish("Done")}}))</script>'
  t.mock.method(globalThis, 'fetch', async (_, options) => {
    calls.push(JSON.parse(options.body))
    return Response.json({status:'completed',output:[{type:'message',content:[{type:'output_text',text:reply}]}]})
  })
  const signal = new AbortController().signal
  const prompt = 'Make a tapping game'
  const html = await generate(prompt, signal)
  assert.equal(html, gameShell + reply)
  assert.equal(fragment(html), html)
  assert.equal(calls[0].model, 'gpt-6-sol')
  assert.equal(calls[0].text.verbosity, 'low')
  assert.equal(calls[0].reasoning.effort, 'low')
  assert.equal(calls[0].store, false)
  assert.equal(await generate('Add more colour', signal, {html}), html)
  assert.equal(JSON.parse(calls[1].input).currentHTML, reply)
  assert.equal(calls[1].model, 'gpt-6-sol')
  assert.equal(calls[1].reasoning.effort, 'low')
  assert.equal(calls.length, 2)
  for (const invalid of ['<div>Play</div>', '<script>playGame("no input")</script>',
    '<script>playGame({frame(){},down(){}</script>', '<script>playGame({frame(){},down(){fetch(1)}})</script>',
    '<script>playGame({frame(){},down(){}})</script><button>Play</button>',
    '<script>playGame({frame(){},down(){}})/*' + 'a'.repeat(14000) + '*/</script>']) {
    reply = invalid
    await assert.rejects(generate(prompt, signal), /Unsupported display/)
  }
  assert.equal(calls.length, 8)
})

test('image replies use the same request quota and have no cacheable body', async t => {
  const bytes = Buffer.from([255, 216, 255, 217])
  const request = await setup(t, async () => bytes)
  for (let i = 0; i < 5; i++) {
    const response = await request({prompt:'a photo of a sunset'})
    assert.equal(response.headers.get('content-type'), 'image/jpeg')
    assert.equal(response.headers.get('cache-control'), 'no-store')
    assert.deepEqual(Buffer.from(await response.arrayBuffer()), bytes)
  }
  assert.equal((await request()).status, 429)
})

test('refinement only accepts a single bounded creation and shares the creation budget', async t => {
  const received = []
  const request = await setup(t, async (prompt, signal, source) => {
    received.push({ prompt, source })
    return source?.jpeg ? image : '<p>Updated</p>'
  })
  const refine = source => request({prompt:'Add stars', ...source}, {}, '/refine')
  const html = '<p>Sky</p>', jpeg = image.toString('base64')
  const tooWide = Buffer.from(image)
  tooWide.writeUInt16BE(2049, tooWide.indexOf(Buffer.from([0xff,0xc0])) + 7)
  for (const invalid of [{}, { html, jpeg }, {html, filename:'x'}, {html:'<iframe></iframe>'},
    {html:'<b>' + 'x'.repeat(16384) + '</b>'}, {jpeg: 'https://invalid.example/x.jpg'},
    {jpeg: '/9j/2Q=='}, {jpeg: tooWide.toString('base64')}, {jpeg: jpeg + '!'}, {prompt:'', html}]) {
    assert.equal((await refine(invalid)).status, 400)
  }
  assert.equal((await refine({jpeg: 'x'.repeat(1401000)})).status, 413)
  assert.equal((await request({prompt:'Add stars', html})).status, 400)
  assert.equal(received.length, 0)
  assert.equal((await (await refine({html})).json()).html, '<p>Updated</p>')
  const photo = await refine({jpeg})
  assert.equal(photo.headers.get('cache-control'), 'no-store')
  assert.deepEqual(Buffer.from(await photo.arrayBuffer()), image)
  assert.deepEqual(received, [{prompt:'Add stars',source:{html}}, {prompt:'Add stars',source:{jpeg}}])
  for (let i=0; i<3; i++) assert.equal((await request()).status, 200)
  assert.equal((await refine({html})).status, 429)
})

test('each refinement sends the latest artwork to the correct provider route exactly once', async t => {
  const previous = process.env.PLAYLAYER_OPENAI_API_KEY
  process.env.PLAYLAYER_OPENAI_API_KEY = 'fixture'
  t.after(() => {
    if (previous === undefined) delete process.env.PLAYLAYER_OPENAI_API_KEY
    else process.env.PLAYLAYER_OPENAI_API_KEY = previous
  })
  const calls = [], jpeg = image.toString('base64')
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    calls.push({url, ...JSON.parse(options.body)})
    if (url.endsWith('/images/edits')) return Response.json({data:[{b64_json:jpeg}]})
    return Response.json({status:'completed',output:[{type:'message',content:[
      {type:'output_text',text:calls.length === 1 ? '<p>Stars</p>' : '<iframe></iframe>'}
    ]}]})
  })
  const signal = new AbortController().signal
  const html = '<script>playScene(scene=>{})</script>'
  const updated = await generate('Add a picture of a star', signal, {html})
  assert.equal(updated, '<p>Stars</p>')
  assert.deepEqual(JSON.parse(calls[0].input), {currentHTML:html,change:'Add a picture of a star'})
  assert.equal(calls[0].store, false)
  assert.ok(calls[0].url.endsWith('/responses'))
  await assert.rejects(generate('Twice as fast', signal, {html:updated}), /Unsupported display/)
  assert.equal(JSON.parse(calls[1].input).currentHTML, updated)
  assert.deepEqual(await generate('Make it brighter', signal, {jpeg}), image)
  assert.equal(calls.length, 3)
  assert.ok(calls[2].url.endsWith('/images/edits'))
  assert.deepEqual(calls[2].images, [{image_url:'data:image/jpeg;base64,' + jpeg}])
  assert.match(calls[2].prompt, /Make it brighter/)
  assert.equal(calls[2].store, false)
  assert.equal(calls[2].model, imageModel)
})

test('solid route accepts bounded geometry, rejects unsafe parts and shares quotas', async t => {
  const part = [1,0,0,0,1,1,1,0,0,0,255]
  for (const bad of [[],[part.slice(1)],Array(41).fill(part),[[5,...part.slice(1)]],
    [[1,0,0,0,0,1,1,0,0,0,255]],[[1,0,0,0,1,1,1,NaN,0,0,1]],['script']]) {
    assert.throws(()=>validateSolid(bad))
  }
  let calls = 0
  const server=relay(host, async()=>'<b>Test</b>', async (prompt, signal, parts)=>{
    calls++
    return parts ?? [part]
  })
  server.listen(0,host.address)
  await once(server,'listening')
  t.after(()=>server.close())
  const post = body=>fetch('http://127.0.0.1:'+server.address().port+'/solid',{
    method:'POST',headers:{'X-Playlayer':'1','Content-Type':'application/json'},body:JSON.stringify(body)
  })
  for(const bad of [{prompt:' '},{prompt:'a',parts:[]},{prompt:'b',html:'<a>'},{prompt:'c',parts:[part],extra:0}])
    assert.equal((await post(bad)).status,400)
  assert.equal(calls,0)
  const first=await post({prompt:'A blue marble'})
  assert.equal(first.headers.get('cache-control'),'no-store')
  assert.deepEqual((await first.json()).parts,[part])
  assert.deepEqual((await (await post({prompt:'Smaller',parts:[part]})).json()).parts,[part])
  for(let n=0;n<3;n++)assert.equal((await post({prompt:'a model'})).status,200)
  assert.equal((await post({prompt:'a sixth'})).status,429)
  assert.equal(calls,5)
})


function response(model) {
  return { status:'completed',output:[{type:'message',content:[{type:'output_text',text:JSON.stringify(model)}]}] }
}

test('solid keeps the previous artwork and repairs common numeric defects locally', async () => {
  const result = await solid('make this in 3D', new AbortController().signal, null, {jpeg:image.toString('base64')},
    async (path,body) => {
      assert.equal(path,'responses')
      assert.equal(body.store,false)
      assert.equal(body.input[0].content[1].image_url,'data:image/jpeg;base64,'+image.toString('base64'))
      return response({parts:[[1,0,0,0,1,-2,0,721,0,-372,'#112233'],['cone',0,1,0,1,1,1,255]]})
    })
  assert.deepEqual(result,[[1,0,0,0,1,2,0.005,1,0,-12,0x112233],[3,0,1,0,1,1,1,0,0,0,255]])
})

test('truncation and malformed output get one alternative assembly with the original reference', async () => {
  for (const bad of [{status:'incomplete',incomplete_details:{reason:'max_output_tokens'}},
                     response({parts:[[0,0,0]]}), response({parts:[]})]) {
    const calls = []
    const parts = await solid('Now make this 3D',new AbortController().signal,null,
      {html:'<svg><title>Polished yellow android</title></svg>'},async (_,body)=>{
        calls.push(body)
        if(calls.length === 1) return bad
        return response({components:[{shape:'box',position:[0.5,0.5,0],size:[0.5,0.7,0.8],
          angles:[0,10,20],colour:'#ffcc33',mirrorX:true}]})
      })
    assert.equal(calls.length,2)
    assert.deepEqual(calls[1].input,calls[0].input)
    assert.match(calls[1].input,/Polished yellow android/)
    assert.notEqual(calls[0].text.format.name,calls[1].text.format.name)
    assert.deepEqual(parts[1],[0,-0.5,0.5,0,0.5,0.7,0.8,0,-10,-20,0xffcc33])
  }
})

test('cancellation, refusals and billing errors stop retries, exhausted attempts fail safely', async () => {
  for(const reason of ['cancel','refusal','auth','bad']) {
    const controller = new AbortController()
    let count=0
    await assert.rejects(solid('turn the previous model',controller.signal,null,null,async ()=>{
      count++
      if(reason==='cancel') controller.abort()
      if(reason==='refusal') return {status:'completed',output:[{type:'message',content:[{type:'refusal'}]}]}
      if(reason==='auth') throw Error('Provider HTTP 401')
      return response({parts:[['not geometry']]})
    }))
    assert.equal(count,reason==='bad'?2:1)
  }
})

test('solid conversion accepts exactly one validated reference and isolates edits',async t=>{
  const part=[1,0,0,0,1,1,1,0,0,0,255]
  const received=[]
  const server=relay(host,async()=>{throw Error('Unexpected render')},async (prompt,signal,parts,reference)=>{
    received.push({parts,reference})
    return [part]
  })
  server.listen(0,host.address)
  await once(server,'listening')
  t.after(()=>server.close())
  const post=body=>fetch('http://127.0.0.1:'+server.address().port+'/solid',{
    method:'POST',headers:{'X-Playlayer':'1','Content-Type':'application/json'},body:JSON.stringify(body)
  })
  const html='<div>Teal robot</div>'
  const jpeg=image.toString('base64')
  for (const reference of [{},{src:'file:///tmp/a'},{jpeg:'invalid'},{html,jpeg},
    {html:'<iframe src="https://invalid.example"></iframe>'},{parts:[]},{parts:[part],html}]) {
    assert.equal((await post({prompt:'this',reference})).status,400)
  }
  assert.equal((await post({prompt:'change',parts:[part],reference:{html}})).status,400)
  assert.equal(received.length,0)
  for (const reference of [{html},{jpeg},{parts:[part]}]) {
    assert.equal((await post({prompt:'this in 3D',reference})).status,200)
    assert.deepEqual(received.at(-1),{parts:undefined,reference})
  }
  assert.equal((await post({prompt:'x'.repeat(2048)})).status,200)
  assert.equal((await post({prompt:'x'.repeat(2049)})).status,400)
  assert.equal((await post({prompt:'paint',parts:[part]})).status,200)
  assert.deepEqual(received.at(-1),{parts:[part],reference:undefined})
})

test('env file loads only the named key and fails closed without revealing contents', t => {
  const folder = mkdtempSync(join(tmpdir(),'playlayer-config-'))
  t.after(() => rmSync(folder,{recursive:true,force:true}))
  const originalSetting = process.env.PLAYLAYER_UNUSED_SETTING
  const file = join(folder,'.env')
  assert.throws(() => relayKey(file), /Cannot read/)
  writeFileSync(file, 'PLAYLAYER_OPENAI_API_KEY=\n')
  assert.throws(() => relayKey(file), /Set PLAYLAYER_OPENAI_API_KEY/)
  writeFileSync(file, 'PLAYLAYER_OPENAI_API_KEY="private marker"')
  assert.throws(() => relayKey(file), e => !e.message.includes('private marker'))
  writeFileSync(file, 'PLAYLAYER_OPENAI_API_KEY="demo-value" # comment\nPLAYLAYER_UNUSED_SETTING=ignored')
  assert.equal(relayKey(file), 'demo-value')
  assert.equal(process.env.PLAYLAYER_UNUSED_SETTING, originalSetting)
})
