import http from 'node:http'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { parseEnv } from 'node:util'
import { homedir, networkInterfaces } from 'node:os'
import { isIPv4 } from 'node:net'
import { pathToFileURL } from 'node:url'
import { configured, fragment, generate, model } from './provider.mjs'
import { solid, validateSolid } from './solid.mjs'

const port = 44821
const privateIP = ip => isIPv4(ip) && /^(?:10\.|192\.168\.|172\.(?:1[6-9]|2\d|3[01])\.)/.test(ip)
const bits = ip => ip.split('.').reduce((n, octet) => (n << 8) + Number(octet), 0)
export function allowed(ip, { address, netmask }) {
  if (address === '127.0.0.1') return ip === address
  return privateIP(ip) && privateIP(address) && ((bits(ip) ^ bits(address)) & bits(netmask)) === 0
}

// Only accept a bounded inline JPEG. Check frame dimensions and a scan before
// forwarding. The headset also decodes the image before sending or displaying it.
function validPhoto(value) {
  if (typeof value !== 'string' || value.length > 1398104) return false
  const bytes = Buffer.from(value, 'base64')
  if (bytes.length < 12 || bytes.length > 1048576 || bytes.toString('base64') !== value ||
      bytes.readUInt16BE(0) !== 0xffd8 || bytes.readUInt16BE(bytes.length - 2) !== 0xffd9) return false
  let frame = false
  let offset = 2
  while (offset + 4 < bytes.length - 2) {
    if (bytes[offset++] !== 0xff) return false
    const marker = bytes[offset++]
    const length = bytes.readUInt16BE(offset)
    if (length < 2 || offset + length >= bytes.length - 2) return false
    if ([0xc0, 0xc1, 0xc2].includes(marker)) {
      if (frame || length < 11 || bytes[offset + 2] !== 8) return false
      const height = bytes.readUInt16BE(offset + 3), width = bytes.readUInt16BE(offset + 5)
      if (!width || !height || width > 2048 || height > 2048) return false
      frame = true
    }
    if (marker === 0xda) return frame && length >= 8
    offset += length
  }
  return false
}

function parseLayer(data, refining, limit = 360) {
  if (Object.keys(data).length !== (refining ? 2 : 1) || typeof data.prompt !== 'string') throw Error()
  const prompt = data.prompt.trim()
  if (!prompt || prompt.length > limit || /[\x00-\x08\x0e-\x1f]/.test(prompt)) throw Error()
  if (!refining) return { prompt }
  if (typeof data.html === 'string' && Buffer.byteLength(data.html) <= 16384 && fragment(data.html) === data.html) {
    return { prompt, source: { html: data.html } }
  }
  if (validPhoto(data.jpeg)) return { prompt, source: { jpeg: data.jpeg } }
  throw Error()
}

export function relay(network, render = generate, sculpt = solid) {
  const inFlight = new Set()
  let recent = []
  const server = http.createServer({ maxHeaderSize: 4096, requestTimeout: 5000, headersTimeout: 4000 }, async (req, res) => {
    const ip = req.socket.remoteAddress
    const send = (status, result = { error: 'Unavailable' }) => {
      res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store',
        'X-Content-Type-Options': 'nosniff', Connection: 'close' })
      res.end(JSON.stringify(result))
    }
    if (!allowed(ip, network) || req.headers.host !== network.address + ':' + req.socket.localPort ||
        req.headers.origin || req.headers['sec-fetch-site'] || req.headers['x-playlayer'] !== '1') return send(403)
    if (render === generate && !configured()) return send(503)
    if (req.method === 'GET' && req.url === '/health') return send(200, { playlayer: 1, refine: 1 })
    const refining = req.url === '/refine'
    const spatial = req.url === '/solid'
    if (req.method !== 'POST' || (!spatial && !refining && req.url !== '/layer')) return send(404)
    if (req.headers['content-type'] !== 'application/json') return send(415)
    const length = Number(req.headers['content-length'])
    const limit = spatial ? 1398104 + 16384 : refining ? 1398104 + 2048 : 2048
    if (!(length > 0 && length <= limit)) return send(413)
    let layer
    try {
      const chunks = []
      for await (const chunk of req) chunks.push(chunk)
      const data = JSON.parse(Buffer.concat(chunks).toString())
      if (spatial && Object.hasOwn(data,'reference')) {
        const ref = data.reference
        if (!ref || typeof ref !== 'object' || Array.isArray(ref) || Object.keys(ref).length !== 1 || Object.hasOwn(data,'parts')) return send(400)
        if (Object.hasOwn(ref,'parts')) layer = {reference:{parts:validateSolid(ref.parts)}}
        else layer = {reference:parseLayer({...ref,prompt:data.prompt},true,2048).source}
        delete data.reference
      }
      if (spatial && Object.hasOwn(data,'parts')) {
        layer = {parts:validateSolid(data.parts)}
        delete data.parts
      }
      layer = {...layer, ...parseLayer(data, refining, spatial ? 2048 : 360)}
    } catch { return send(400) }
    const now = Date.now()
    recent = recent.filter(entry => now - entry.time < 3600000)
    if (inFlight.has(ip) || inFlight.size >= 2 || recent.length >= 30 ||
        recent.filter(entry => entry.ip === ip && now - entry.time < 60000).length >= 5) return send(429)
    inFlight.add(ip)
    recent.push({ ip, time: now })
    const controller = new AbortController()
    res.once('close', () => controller.abort())
    try {
      if (spatial) {
        const parts = validateSolid(await sculpt(layer.prompt, controller.signal, layer.parts, layer.reference))
        return send(200, {parts, model, milliseconds: Date.now()-now})
      }
      const result = await render(layer.prompt, controller.signal, layer.source)
      if (Buffer.isBuffer(result)) {
        res.writeHead(200, { 'Content-Type': 'image/jpeg', 'Content-Length': result.length,
          'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', Connection: 'close' })
        res.end(result)
      } else {
        send(200, { html: result, model, milliseconds: Date.now() - now })
      }
    } catch (error) {
      if (error.message === 'Refused') return send(422)
      const reason = ['Incomplete', 'Output limit', 'Unsupported display', 'Key unavailable'].includes(error.message) ||
        /^Provider HTTP [0-9]{3}$/.test(error.message) ? error.message :
        error.name === 'TimeoutError' ? 'Timeout' : 'Request failed'
      console.warn('Layer unavailable:', reason, Date.now() - now, 'ms')
      if (!res.destroyed) send(reason === 'Timeout' ? 504 :
        ['Output limit', 'Incomplete', 'Unsupported display'].includes(reason) ? 422 : 503)
    } finally { inFlight.delete(ip) }
  })
  server.maxConnections = 12
  server.setTimeout(93000, socket => socket.destroy())
  server.on('clientError', (_, socket) => socket.destroy())
  return server
}

// Only the server entry point loads credentials. Limit the file to the
// relay key so other env-file settings cannot override process behaviour.
export function relayKey(file = join(homedir(), '.config', 'playlayer', '.env')) {
  let key
  try {
    key = parseEnv(readFileSync(file, 'utf8')).PLAYLAYER_OPENAI_API_KEY?.trim()
  } catch {
    throw Error('Cannot read ~/.config/playlayer/.env. See the README for Mac setup.')
  }
  if (!key || /\s/.test(key)) throw Error('Set PLAYLAYER_OPENAI_API_KEY in ~/.config/playlayer/.env.')
  return key
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    process.env.PLAYLAYER_OPENAI_API_KEY = relayKey()
  } catch (error) {
    console.error(error.message)
    process.exit(1)
  }
  const name = process.argv[2] ?? 'lo0'
  const network = /^(lo0|en\d+)$/.test(name) && networkInterfaces()[name]?.find(n =>
    n.family === 'IPv4' && (n.address === '127.0.0.1' || privateIP(n.address)))
  if (!network) throw Error('Choose a private Mac interface')
  relay(network).listen(port, network.address, () => console.log('Playlayer on', network.address, port, model))
}
