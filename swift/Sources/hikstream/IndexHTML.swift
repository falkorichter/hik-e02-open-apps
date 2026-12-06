// Viewer page served at "/" (same as src/index_html.c in the C version).
let indexHTML = """
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>HIKMICRO E02</title>
<style>
  html,body{margin:0;height:100%;background:#111;color:#ddd;font:14px -apple-system,system-ui,sans-serif}
  body{display:flex;flex-direction:column;align-items:center;justify-content:center;gap:12px}
  img{height:min(85vh,960px);aspect-ratio:3/4;image-rendering:pixelated;background:#000}
  .bar{display:flex;gap:8px}
  button,a{background:#2a2a2a;color:#ddd;border:1px solid #444;border-radius:6px;padding:6px 12px;text-decoration:none;cursor:pointer;font:inherit}
</style></head><body>
<img id="v" src="/stream.mjpg" alt="thermal stream">
<div class="bar">
  <button id="smooth">Toggle smoothing</button>
  <a href="/snapshot.jpg" download="hikmicro.jpg">Snapshot</a>
  <a href="/stream.mjpg">Raw stream</a>
</div>
<script>
  const v=document.getElementById('v');
  document.getElementById('smooth').onclick=()=>{v.style.imageRendering=v.style.imageRendering==='auto'?'pixelated':'auto'};
  v.onerror=()=>setTimeout(()=>{v.src='/stream.mjpg?'+Date.now()},1000);
</script>
</body></html>
"""
