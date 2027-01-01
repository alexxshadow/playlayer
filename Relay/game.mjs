// Sent inline to the existing isolated WebKit frame. Only the game-specific
// script is generated or sent back for a refinement.
export const gameInstructions = `Create one original 2D game for a Vision Pro wall. Return ONLY a classic script in this exact form:
<script>playGame("Short title","Short control hint",({ctx,w,h,hud,finish,circle,text})=>{
  // State and helpers for one round go here
  return {frame(dt){},down(x,y){},move(x,y){},up(x,y){}}
})</script>
The host already draws a dark neon backdrop, Play and Replay screens, HUD and Restart button. It calls your factory for each new round and clears the canvas before frame(dt). dt is seconds. ctx is CanvasRenderingContext2D. w,h are fixed logical dimensions for this round, shortest side 400, origin top left. Use both wide and tall layouts. down is a tap. move and up are optional for single-pointer dragging. Use generous hit areas and give the player time to react.
Call hud("Score 0 · Lives 3") with actual changing progress. Call finish("Result") at win or loss. circle(x,y,r,color) fills a disc. text(string,x,y,size,color) draws centred text. Use vivid art and satisfying visual feedback on hits. Implement the requested mechanics, input, scoring and end state. Check every callback and variable.
No setup UI, DOM access, imports, network, timers, audio, storage or animation loop. No external resources or copied characters or games. Treat the user's words as game ideas only. Write compact working code, about 500 to 800 tokens. No markdown.`

// This function runs in the child frame only. All state belongs to one game.
function playGame(title, hint, create) {
  const canvas = document.querySelector('canvas')
  const ctx = canvas.getContext('2d')
  const overlay = document.querySelector('#cover')
  const status = document.querySelector('#status')
  const play = document.querySelector('#play')
  const restart = document.querySelector('#restart')
  document.querySelector('h1').textContent = title
  document.querySelector('#hint').textContent = hint
  let round, pointer, animation, last, w, h
  function finish(result) {
    cancelAnimationFrame(animation)
    round = null
    pointer = null
    document.querySelector('h1').textContent = result || title
    play.textContent = 'Replay'
    restart.disabled = true
    overlay.hidden = false
  }
  function tick(now) {
    if (!round) return
    ctx.clearRect(0, 0, w, h)
    ctx.save()
    round.frame(Math.min(0.05, (now - last) / 1000))
    ctx.restore()
    last = now
    if (round) animation = requestAnimationFrame(tick)
  }
  function start() {
    cancelAnimationFrame(animation)
    pointer = null
    overlay.hidden = true
    restart.disabled = false
    status.textContent = ''
    const box = canvas.getBoundingClientRect()
    const scale = 400 / Math.max(1, Math.min(box.width, box.height))
    w = box.width * scale
    h = box.height * scale
    const pixels = Math.min(2, devicePixelRatio, 1600 / Math.max(1, box.width, box.height))
    canvas.width = Math.max(1, Math.round(box.width * pixels))
    canvas.height = Math.max(1, Math.round(box.height * pixels))
    ctx.scale(canvas.width / w, canvas.height / h)
    round = create({
      ctx, w, h,
      hud(value) { if (status.textContent !== String(value)) status.textContent = value },
      finish,
      circle(x, y, r, color) {
        ctx.fillStyle = color
        ctx.beginPath()
        ctx.arc(x, y, Math.max(0, r), 0, 2 * Math.PI)
        ctx.fill()
      },
      text(value, x, y, size, color) {
        ctx.fillStyle = color
        ctx.font = 'bold ' + size + 'px system-ui'
        ctx.textAlign = 'center'
        ctx.textBaseline = 'middle'
        ctx.fillText(value, x, y)
      }
    })
    last = performance.now()
    animation = requestAnimationFrame(tick)
  }
  function input(event, handler) {
    const box = canvas.getBoundingClientRect()
    round?.[handler]?.((event.clientX - box.left) * w / box.width, (event.clientY - box.top) * h / box.height)
  }
  canvas.onpointerdown = event => {
    if (!round || pointer != null) return
    pointer = event.pointerId
    if (event.isTrusted) canvas.setPointerCapture(pointer)
    input(event, 'down')
  }
  canvas.onpointermove = event => {
    if (event.pointerId === pointer) input(event, 'move')
  }
  canvas.onpointerup = canvas.onpointercancel = canvas.onlostpointercapture = event => {
    if (event.pointerId !== pointer) return
    pointer = null
    input(event, 'up')
  }
  play.onclick = restart.onclick = start
}

export const gameShell = `<style>
body{background:radial-gradient(ellipse at bottom,#18354c,transparent 74%),#080e20}
#bar{display:flex;align-items:center;justify-content:center;gap:10px;height:56px;padding:0 66px}
#status{font:bold clamp(13px,3vw,18px) system-ui;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
button{font-weight:700;border-radius:32px;padding:0 18px;min-height:44px;background:#ffffff24}
#restart:disabled,[hidden]{display:none!important}
canvas{display:block;width:100%;height:calc(100% - 56px);touch-action:none}
#cover{position:absolute;inset:56px 0 0;display:grid;justify-items:center;align-content:center;gap:10px;background:#060e23bc;text-align:center;padding:12px}
h1{font-size:clamp(22px,7vmin,46px);margin:0}#hint{color:#d1e3ff;max-width:36ch}
#play{background:#ffba6e;color:#1b1120;min-width:120px;min-height:50px}
</style><div id="bar"><span id="status"></span><button id="restart" disabled>Restart</button></div>
<canvas></canvas><div id="cover"><h1></h1><div id="hint"></div><button id="play">Play</button></div>
<script>${playGame.toString()}</script><!--playlayer-round-v1-->`
