import Foundation

enum Sandbox {
    // Installed in the generated child frame only. The model supplies the objects and animation.
    static let stage = #"""
    window.playScene = setup => {
      const scene = new THREE.Scene();
      const camera = new THREE.PerspectiveCamera(45, 1, 0.1, 100);
      camera.position.z = 5;
      const key = new THREE.DirectionalLight(0xfff1dc, 2.4);
      key.position.set(3, 5, 4);
      scene.add(key, new THREE.HemisphereLight(0xd9edff, 0x645375, 1.6));
      let renderer;
      try {
        renderer = new THREE.WebGLRenderer({antialias: true, alpha: true});
      } catch {
        document.body.textContent = "3D is unavailable. Try an illustration instead.";
        return;
      }
      const canvas = renderer.domElement;
      canvas.style.cssText = "display:block;touch-action:none";
      document.body.append(canvas);
      function resize() {
        const width = Math.max(1, innerWidth), height = Math.max(1, innerHeight);
        camera.aspect = width / height;
        camera.zoom = Math.min(1, camera.aspect);
        camera.updateProjectionMatrix();
        renderer.setPixelRatio(Math.min(1.5, devicePixelRatio, 1536 / Math.max(width, height)));
        renderer.setSize(width, height);
      }
      resize();
      addEventListener("resize", resize);
      canvas.onpointerdown = e => canvas.setPointerCapture(e.pointerId);
      canvas.onpointermove = e => {
        if (!canvas.hasPointerCapture(e.pointerId)) return;
        scene.rotation.y += e.movementX * 0.01;
        scene.rotation.x += e.movementY * 0.01;
      };
      const animate = setup(scene, camera);
      let last = -Infinity;
      renderer.setAnimationLoop(ms => {
        if (document.hidden || ms - last < 32) return;
        last = ms;
        if (typeof animate === "function") animate(ms / 1000);
        renderer.render(scene, camera);
      });
    };
    """#

    static let rules = #"""
    [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}},
     {"trigger":{"url-filter":"^data:image/","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}]
    """#

    static func document(_ fragment: String) -> String {
        let policy = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; object-src 'none'; connect-src 'none'; worker-src 'none'; media-src 'none'; font-src 'none'"
        let child = """
        <!DOCTYPE html><meta charset=utf-8>
        <meta http-equiv="Content-Security-Policy" content="\(policy); frame-src 'none'">
        <meta name="referrer" content="no-referrer">
        <style>*{box-sizing:border-box}html,body{margin:0;width:100%;height:100%;overflow:hidden}
        body{font:16px system-ui;background:#101528;color:white;-webkit-user-select:none}
        button{border:0;color:white;font:inherit;touch-action:manipulation;cursor:pointer}button:active{filter:brightness(140%)}</style>
        <body>\(fragment)</body>
        """
        let escaped = child.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!DOCTYPE html><meta charset=utf-8>
        <meta http-equiv="Content-Security-Policy" content="\(policy); frame-src about: 'self'">
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <style>html,body,iframe{border:0;margin:0;display:block;width:100%;height:100%;overflow:hidden}</style>
        <iframe title="Playlayer" sandbox="allow-scripts" allow="camera 'none'; microphone 'none'; geolocation 'none'; autoplay 'none'; fullscreen 'none'; clipboard-read 'none'; clipboard-write 'none'; payment 'none'" srcdoc="\(escaped)"></iframe>
        """
    }
}
