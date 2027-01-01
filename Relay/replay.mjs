// Loopback-only simulator test fixture. No access to the model or credentials.
import { readFileSync } from 'node:fs'
import http from 'node:http'
import { relay } from './server.mjs'
import { fragment } from './provider.mjs'
import { image } from './fixture.mjs'

const host = {address:'127.0.0.1',netmask:'255.0.0.0'}
const sample = '<svg aria-label="Violet planet with copper rings and glowing stars"><circle cx="50" cy="50" r="35" fill="purple"/></svg>'
const html = process.argv[2] ? fragment(JSON.parse(readFileSync(process.argv[2], 'utf8')).html) : sample
relay(host, async (prompt, signal, source) => {
  if (prompt === 'No relay response') throw Error('Expected failure')
  if (prompt === 'Add stars') {
    if (source?.html !== '<p>Night sky</p>') throw Error('Wrong display')
    return html
  }
  if (prompt === 'Make it brighter') {
    if (source?.jpeg !== image.toString('base64')) throw Error('Wrong photo')
    return image
  }
  if (prompt === 'A photo of the coast at dusk') return image
  if (prompt === 'An invalid photo') return Buffer.from('invalid')
  console.log('Returning fixture')
  return html
}).listen(44823, host.address)

// A second loopback quota allows solid requests alongside five web/photo cases.
relay(host, async () => { throw Error('Expected solid') }, async (prompt, signal, parts, reference) => {
  if (prompt === 'Now make this in 3D' && reference?.jpeg === image.toString('base64'))
    return [[0,0,0,0,1,1,1,0,0,0,1193046]]
  if (prompt === 'Now make this in 3D' && reference?.html === '<div>Teal robot</div>')
    return [[1,0,0,0,1,1,1,0,0,0,1122867]]
  if (prompt === 'Make it blue' && parts?.[0]?.[10] === 16711680) return [[1,0,0,0,1,1,1,0,0,0,255]]
  if (prompt === 'A scarlet moon' && !parts) return [[1,0,0,0,1,1,1,0,0,0,16711680]]
  if (prompt === 'Create me a teapot' && !parts) return [[0,0,0,0,1.6,0.8,1,0,0,0,13532626]]
  throw Error('Unexpected solid')
}).listen(44824, host.address)
http.createServer((req,res) => {
  console.error('Unexpected network probe')
  res.end('reached')
}).listen(44822, host.address, () => console.log('Replay and network observer ready'))
