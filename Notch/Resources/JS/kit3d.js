// Kit3D v2: Notch's 3D studio on three.js (our own code).
// Real materials (steel, brass, glass, circuit board ...) under a soft studio light with a light hatch,
// detailed parts (bladed rotors, toothed gears, springs, turned and extruded bodies, 3D arrows),
// animated cutaways, exploded views, camera moves, pastel chip labels on leader lines, and every
// named part clickable (reported to Notch so a click zooms into that part).
// + ink outline (opts.ink), solid cut caps, bowed leaders: ported by claude-restore-63, 2 Dec 2026
// + studio v3 (neutral grade, warm key + cool rim, contact pool) and idle throttle: claude-restore-63, 2 Dec 2026
// + general toolkit (from/to, arrays, bevels, svg extrude, surface, loft, thick, motions, everyday materials): claude-restore-63, 3 Dec 2026
window.Kit3D = (function () {
  const PAL = {
    clay: 0xd9d5cc, white: 0xf4f1ea, dark: 0x5b5f68, black: 0x26282c,
    artery: 0xc4453b, vein: 0x4d6fb3, muscle: 0xb5544a, fat: 0xe8cf8c, flesh: 0xd47f74, skin: 0xe8b49a, leaf: 0x5fa35a, bark: 0x7a5a3c,
    blue: 0x8fb8e0, salmon: 0xee9f8a, purple: 0xa99ce8, orange: 0xf2b35e, green: 0x8fcb9f, yellow: 0xf0d264, red: 0xe07a7a
  };
  const CHIP = {   // label chips: [fill, border]
    yellow: ['#FBEFB4', '#D9B44A'], salmon: ['#F9D5CB', '#D98872'], green: ['#D3EEDB', '#6FB685'],
    blue: ['#D6E7F7', '#6E9FCF'], purple: ['#E2DCFA', '#8E80D6'], orange: ['#FBE0BD', '#D9984A'], white: ['#FFFFFF', '#9A968C']
  };
  const CHIP_ORDER = ['yellow', 'salmon', 'green', 'blue', 'purple', 'orange'];
  // material presets: real-world surfaces
  const MATS = {
    steel:     { color: 0xb4bac3, metalness: 0.8, roughness: 0.38, hatch: true },
    darksteel: { color: 0x666b74, metalness: 0.8, roughness: 0.42, hatch: true },
    aluminium: { color: 0xd2d5da, metalness: 0.7, roughness: 0.3 },
    chrome:    { color: 0xe6e8ec, metalness: 1.0, roughness: 0.12 },
    brass:     { color: 0xa9813a, metalness: 0.9, roughness: 0.34, hatch: true },
    gold:      { color: 0xe8be4e, metalness: 1.0, roughness: 0.18 },
    copper:    { color: 0xc4774a, metalness: 0.9, roughness: 0.33 },
    rubber:    { color: 0x2b2c30, metalness: 0.0, roughness: 0.92 },
    plastic:   { color: 0xeeeeea, metalness: 0.0, roughness: 0.42 },
    pcb:       { color: 0x2f8c58, metalness: 0.1, roughness: 0.55 },
    chip:      { color: 0x25272b, metalness: 0.25, roughness: 0.45 },
    ceramic:   { color: 0xf3f0ea, metalness: 0.0, roughness: 0.2, clearcoat: 0.6 },
    clay:      { color: 0xd9d5cc, metalness: 0.0, roughness: 0.85 },
    wood:      { color: 0xb3824e, metalness: 0.0, roughness: 0.72 },
    flesh:     { color: 0xd47f74, metalness: 0.0, roughness: 0.5, clearcoat: 0.35 },
    bone:      { color: 0xeee6d3, metalness: 0.0, roughness: 0.6 },
    glass:     { color: 0xdcecf8, metalness: 0.0, roughness: 0.05, opacity: 0.2, clearcoat: 1 },
    water:     { color: 0x5ea8e2, metalness: 0.0, roughness: 0.08, opacity: 0.55, clearcoat: 1 },
    hot:       { color: 0xf26a1f, emissive: 0xff4a00, emissiveIntensity: 0.55, roughness: 0.55 },
    cold:      { color: 0x9fd2ff, emissive: 0x2f8fff, emissiveIntensity: 0.5, roughness: 0.6 },
    glow:      { color: 0xfff3c4, emissive: 0xffd34a, emissiveIntensity: 1.2, roughness: 0.6 },
    // everyday surfaces (patch G)
    iron:      { color: 0x5a5e66, metalness: 0.6, roughness: 0.6, hatch: true },
    paint:     { color: 0x5aa8f5, metalness: 0.05, roughness: 0.35, clearcoat: 0.6 },
    fabric:    { color: 0x8a8f99, metalness: 0.0, roughness: 0.95 },
    leather:   { color: 0x7a4a2c, metalness: 0.0, roughness: 0.6, clearcoat: 0.15 },
    stone:     { color: 0x9a968c, metalness: 0.0, roughness: 0.9 },
    concrete:  { color: 0xb9b5ad, metalness: 0.0, roughness: 0.95 },
    brick:     { color: 0xb5553a, metalness: 0.0, roughness: 0.9 },
    tile:      { color: 0xeceae4, metalness: 0.0, roughness: 0.3, clearcoat: 0.4 },
    foliage:   { color: 0x5b9a4e, metalness: 0.0, roughness: 0.8 },
    bark:      { color: 0x6e5038, metalness: 0.0, roughness: 0.95 },
    fur:       { color: 0xd9a066, metalness: 0.0, roughness: 1.0 },
    paper:     { color: 0xfaf7f0, metalness: 0.0, roughness: 0.95 },
    cardboard: { color: 0xc49a6c, metalness: 0.0, roughness: 0.9 },
    ice:       { color: 0xd6f0ff, metalness: 0.0, roughness: 0.1, opacity: 0.6, clearcoat: 1 }
  };
  const isLight = c => { const m = /#?([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})/i.exec(c || ''); return m ? (parseInt(m[1], 16) + parseInt(m[2], 16) + parseInt(m[3], 16)) > 380 : false; };
  // a palette word, a material word, '#hex' or any CSS colour name ('navy', 'tomato')
  const col = c => { if (typeof c === 'number') return c; if (PAL[c] !== undefined) return PAL[c]; if (MATS[c]) return MATS[c].color;
    if (typeof c === 'string') { const t = new THREE.Color(); try { t.setStyle(c, THREE.SRGBColorSpace); return t.getHex(THREE.SRGBColorSpace); } catch (e) {} } return PAL.clay; };
  const easeIO = t => t < .5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
  const backOut = t => { const c = 1.6; return 1 + (c + 1) * Math.pow(t - 1, 3) + c * Math.pow(t - 1, 2); };

  let hatchTex = null;
  function hatch() {
    if (hatchTex) return hatchTex;
    const c = document.createElement('canvas'); c.width = c.height = 128;
    const g = c.getContext('2d');
    g.fillStyle = '#fff'; g.fillRect(0, 0, 128, 128);
    g.strokeStyle = 'rgba(70,74,82,0.16)'; g.lineWidth = 1.2;
    for (let i = -128; i < 256; i += 7) { g.beginPath(); g.moveTo(i, 0); g.lineTo(i + 128, 128); g.stroke(); }
    hatchTex = new THREE.CanvasTexture(c);
    hatchTex.wrapS = hatchTex.wrapT = THREE.RepeatWrapping; hatchTex.repeat.set(3, 3);
    hatchTex.colorSpace = THREE.SRGBColorSpace;
    return hatchTex;
  }

  // a soft photo-studio environment (big softbox overhead, key and fill panels) for real reflections
  function studioEnv(renderer) {
    const pm = new THREE.PMREMGenerator(renderer);
    const s = new THREE.Scene();
    s.add(new THREE.Mesh(new THREE.BoxGeometry(12, 12, 12), new THREE.MeshBasicMaterial({ color: 0x5e5b56, side: THREE.BackSide })));
    const panel = (w, h, p, i, tint = 0xffffff) => {
      const m = new THREE.Mesh(new THREE.PlaneGeometry(w, h), new THREE.MeshBasicMaterial({ color: new THREE.Color(tint).multiplyScalar(i), side: THREE.DoubleSide }));
      m.position.set(p[0], p[1], p[2]); m.lookAt(0, 0, 0); s.add(m);
    };
    panel(5, 2.6, [1.2, 5.8, 0.8], 2.2);
    panel(3, 5, [5.8, 1.5, 2], 2.4);
    panel(3, 5, [-5.8, 0.8, -1.5], 1.1, 0xdfe8ff);
    panel(8, 1.2, [0, -0.6, 5.8], 1.5, 0xfff1df);
    panel(2, 6, [-2, 1, -5.8], 1.6);
    const tex = pm.fromScene(s, 0.035).texture; pm.dispose();
    return tex;
  }

  function scene(opts = {}) {
    const host = document.querySelector(opts.el || '#stage');
    const W = host.clientWidth, H = host.clientHeight;
    const css = getComputedStyle(document.body);
    const ink = css.getPropertyValue('--ink').trim() || '#1E1E1E';
    const renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true });
    renderer.setPixelRatio(Math.min(1.5, window.devicePixelRatio || 1.5));   // 2x Retina tripled the GPU buffers for little visible gain
    renderer.setSize(W, H);
    renderer.outputColorSpace = THREE.SRGBColorSpace;
    const neutral = THREE.NeutralToneMapping !== undefined && opts.tone !== 'aces';
    renderer.toneMapping = neutral ? THREE.NeutralToneMapping : THREE.ACESFilmicToneMapping;
    renderer.toneMappingExposure = opts.exposure ?? (neutral ? 1.0 : 1.05);
    const modern = +THREE.REVISION >= 155;             // physical light units: intensities x PI vs r149
    renderer.shadowMap.enabled = true; renderer.shadowMap.type = +THREE.REVISION >= 180 ? THREE.PCFShadowMap : THREE.PCFSoftShadowMap;
    renderer.localClippingEnabled = true;
    Object.assign(renderer.domElement.style, { position: 'absolute', inset: '0' });
    host.appendChild(renderer.domElement);

    const sc = new THREE.Scene();
    sc.environment = studioEnv(renderer);
    const cam = new THREE.PerspectiveCamera(30, W / H, 0.05, 400);
    const L = modern ? Math.PI : 1;
    const key = new THREE.DirectionalLight(0xfff3e4, (opts.key ?? 1.35) * L);
    key.position.set(5, 10, 6); key.castShadow = true;
    key.shadow.mapSize.set(1024, 1024); key.shadow.radius = 6; key.shadow.blurSamples = 16; key.shadow.bias = -0.0004; key.shadow.normalBias = 0.015;
    Object.assign(key.shadow.camera, { left: -9, right: 9, top: 9, bottom: -9 });
    sc.add(key); sc.add(key.target);
    sc.add(new THREE.HemisphereLight(0xffffff, 0xcfc7b8, (opts.fill ?? 0.4) * L));
    const rim = new THREE.DirectionalLight(0xd6e2ff, (opts.rim ?? 0.75) * L); sc.add(rim); sc.add(rim.target);
    // contact shadow: a soft dark pool right under the object, so it sits on the card instead of floating
    const pool = (() => {
      const c = document.createElement('canvas'); c.width = c.height = 128; const g = c.getContext('2d');
      const r = g.createRadialGradient(64, 64, 0, 64, 64, 64);
      r.addColorStop(0, 'rgba(0,0,0,0.55)'); r.addColorStop(0.45, 'rgba(0,0,0,0.22)'); r.addColorStop(1, 'rgba(0,0,0,0)');
      g.fillStyle = r; g.fillRect(0, 0, 128, 128);
      const m = new THREE.Mesh(new THREE.PlaneGeometry(1, 1), new THREE.MeshBasicMaterial({ map: new THREE.CanvasTexture(c), transparent: true, depthWrite: false, opacity: opts.pool ?? 0.5, toneMapped: false }));
      m.rotation.x = -Math.PI / 2; m.renderOrder = -1; sc.add(m); return m;
    })();
    const floor = new THREE.Mesh(new THREE.PlaneGeometry(60, 60), new THREE.ShadowMaterial({ opacity: opts.shadow ?? 0.15 }));
    floor.rotation.x = -Math.PI / 2; floor.receiveShadow = true; sc.add(floor);

    const world = new THREE.Group(); sc.add(world);
    // LIVE (the card runs while Claude is still writing): hidden parts show as faint pencil ghosts as they arrive,
    // the camera re-frames as the model grows, and the narrated story inks them in on their beats.
    let live = !!document.querySelector('[data-notch-live]'), storyStarted = false;
    const ghostMat = new THREE.MeshBasicMaterial({ color: 0x8c8676, transparent: true, opacity: 0.2, depthWrite: false });
    const ghosts = new Set();
    function ghostUp(m) {
      m.visible = true; m.userData.ghost = true; ghosts.add(m);
      m.traverse(c => {
        if (c.userData.isHull || c.userData.isCap || c.isLineSegments) { c.userData.wasVis = c.visible; c.visible = false; return; }
        if (c.material && !c.userData.realMat) { c.userData.realMat = c.material; c.material = ghostMat; }
      });
    }
    function unghost(m, keepVisible) {
      if (!m.userData.ghost) return; m.userData.ghost = false; ghosts.delete(m);
      m.traverse(c => {
        if (c.userData.wasVis !== undefined) { c.visible = c.userData.wasVis; delete c.userData.wasVis; return; }
        if (c.userData.realMat) { c.material = c.userData.realMat; delete c.userData.realMat; }
      });
      m.visible = !!keepVisible;
    }
    let refitTimer = 0;
    function refitSoon() {
      if (!live || storyStarted) return;
      clearTimeout(refitTimer);
      refitTimer = setTimeout(() => { if (!started) return; fit(); worldBox = new THREE.Box3().setFromObject(world); moveCam(camDir.toArray(), { dur: 0.7 }); }, 220);
    }
    if (live && window.Kit && Kit.story) {
      const origStory = Kit.story;
      Kit.story = function () { storyStarted = true; [...ghosts].forEach(g => unghost(g, false)); fit(); worldBox = new THREE.Box3().setFromObject(world); moveCam(camDir.toArray(), { dur: 0.6 }); return origStory.apply(this, arguments); };
    }
    window.addEventListener('notchlivedone', () => { if (!storyStarted) { [...ghosts].forEach(g => unghost(g, false)); api.show([...parts, ...world.children].filter(o => !o.visible)); } live = false; });
    const labels = [], spinners = [], flows = [], anims = [], cuts = [], movers = [];
    const parts = [];          // named, clickable meshes/groups

    // ---------- ink outline (opts.ink): each solid part's own shape pushed out along welded normals, back faces only ----------
    const inkOn = opts.ink !== false, inkW = opts.inkWidth ?? 0.02;
    const inkCol = new THREE.Color(opts.inkColor ?? (new THREE.Color(ink).getHSL({}).l > 0.6 ? 0x0b0d12 : 0x26231f));
    const geoCache = new Map();
    const pkey = (a, i) => a.getX(i).toFixed(4) + ',' + a.getY(i).toFixed(4) + ',' + a.getZ(i).toFixed(4);
    function welded(geo) {             // one id per distinct position (shared corners, seams, cap rims)
      let w = geoCache.get(geo.uuid); if (w) return w;
      const p = geo.getAttribute('position'), ids = new Uint32Array(p.count), map = new Map();
      for (let i = 0; i < p.count; i++) { const k = pkey(p, i); let id = map.get(k); if (id === undefined) { id = map.size; map.set(k, id); } ids[i] = id; }
      w = { ids, n: map.size }; geoCache.set(geo.uuid, w); return w;
    }
    function hullGeo(geo) {
      const key = geo.uuid + ':hull'; let g = geoCache.get(key); if (g) return g;
      const nrm = geo.getAttribute('normal'), { ids, n } = welded(geo), acc = new Float32Array(n * 3);
      for (let i = 0; i < ids.length; i++) { acc[ids[i] * 3] += nrm.getX(i); acc[ids[i] * 3 + 1] += nrm.getY(i); acc[ids[i] * 3 + 2] += nrm.getZ(i); }
      const hn = new Float32Array(ids.length * 3);
      for (let i = 0; i < ids.length; i++) {
        let x = acc[ids[i] * 3], y = acc[ids[i] * 3 + 1], z = acc[ids[i] * 3 + 2], l = Math.hypot(x, y, z) || 1;
        hn[i * 3] = x / l; hn[i * 3 + 1] = y / l; hn[i * 3 + 2] = z / l;
      }
      g = new THREE.BufferGeometry(); g.setAttribute('position', geo.getAttribute('position')); g.setAttribute('hullN', new THREE.BufferAttribute(hn, 3));
      if (geo.index) g.setIndex(geo.index); g.groups = geo.groups;
      geoCache.set(key, g); return g;
    }
    function hullMat(w) {
      return new THREE.ShaderMaterial({
        uniforms: { c: { value: inkCol }, w: { value: w } },
        vertexShader: 'uniform float w; attribute vec3 hullN;\n#include <clipping_planes_pars_vertex>\nvoid main(){ vec4 mvPosition = modelViewMatrix * vec4(position + hullN * w, 1.0);\n#include <clipping_planes_vertex>\ngl_Position = projectionMatrix * mvPosition; }',
        fragmentShader: 'uniform vec3 c;\n#include <clipping_planes_pars_fragment>\nvoid main(){\n#include <clipping_planes_fragment>\ngl_FragColor = vec4(c, 1.0); }',
        side: THREE.BackSide, clipping: true
      });
    }
    const tmpV = new THREE.Vector3();
    function inkUp(root, o) {
      const list = [];
      root.traverse(c => {
        if (!c.isMesh || c.userData.isHull || c.userData.isCap || !c.geometry.getAttribute('normal')) return;
        if (c.material.transparent || c.material.opacity < 1) return;
        if (!c.geometry.boundingBox) c.geometry.computeBoundingBox();
        c.geometry.boundingBox.getSize(tmpV).multiply(c.scale);
        const big = Math.max(tmpV.x, tmpV.y, tmpV.z), small = Math.min(...[tmpV.x, tmpV.y, tmpV.z].filter(v => v > 1e-5));
        if (big < 0.05) return;                     // skip tiny bits (pins, jewels): cheap, and they'd read as ink blots
        list.push([c, Math.min(o.inkWidth ?? inkW, Math.max(0.004, small * 0.35))]);
      });
      list.forEach(([c, w]) => {
        const h = new THREE.Mesh(hullGeo(c.geometry), c.material.clippingPlanes ? Object.assign(hullMat(w), { clippingPlanes: c.material.clippingPlanes }) : hullMat(w));
        h.userData.isHull = true; h.raycast = () => {}; h.castShadow = h.receiveShadow = false; c.add(h);
      });
    }
    // closed (watertight) shape? every edge shared by exactly two triangles. Zero-thickness shells are not, so they get no cap.
    function isClosed(geo) {
      const key = geo.uuid + ':closed'; if (geoCache.has(key)) return geoCache.get(key);
      const { ids } = welded(geo), idx = geo.index ? geo.index.array : null, cnt = idx ? idx.length : ids.length, E = new Map();
      for (let t = 0; t + 2 < cnt; t += 3) {
        const v = [0, 1, 2].map(j => ids[idx ? idx[t + j] : t + j]);
        if (v[0] === v[1] || v[1] === v[2] || v[0] === v[2]) continue;       // degenerate (apex, pole)
        for (let j = 0; j < 3; j++) { const a = v[j], b = v[(j + 1) % 3], k = a < b ? a + '_' + b : b + '_' + a; E.set(k, (E.get(k) || 0) + 1); }
      }
      let ok = E.size > 0; for (const c of E.values()) if (c !== 2) { ok = false; break; }
      geoCache.set(key, ok); return ok;
    }

    const ov = document.createElement('div');
    Object.assign(ov.style, { position: 'absolute', inset: '0', pointerEvents: 'none' });
    host.appendChild(ov);
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    svg.setAttribute('width', W); svg.setAttribute('height', H);
    Object.assign(svg.style, { position: 'absolute', inset: '0', overflow: 'visible' });
    ov.appendChild(svg);

    function mat(o = {}) {
      if (typeof o.mat === 'string' && o.mat.startsWith('paint:')) o = Object.assign({}, o, { mat: 'paint', color: o.mat.slice(6) });
      if (o.mat && !MATS[o.mat]) o = Object.assign({}, o, { color: o.color || o.mat, mat: undefined });   // 'black', 'navy'...: a painted colour
      const name = o.mat || (MATS[o.color] ? o.color : null);
      const p = name ? MATS[name] : { color: col(o.color), metalness: 0, roughness: 0.5 };   // a pastel = painted part
      const opacity = o.opacity ?? p.opacity ?? 1;
      const m = new THREE.MeshPhysicalMaterial({
        color: o.color && name !== o.color ? col(o.color) : p.color,
        metalness: o.metalness ?? p.metalness ?? 0, roughness: o.roughness ?? p.roughness ?? 0.5,
        clearcoat: p.clearcoat || 0, clearcoatRoughness: 0.2,
        emissive: p.emissive ?? 0x000000, emissiveIntensity: p.emissiveIntensity ?? 0,
        transparent: opacity < 1, opacity, side: THREE.DoubleSide, envMapIntensity: opacity < 1 ? 1.6 : 1
      });
      if ((o.hatch ?? p.hatch) && opacity >= 1) m.map = hatch();
      if (opacity < 1) m.depthWrite = false;
      return m;
    }
    function edges(mesh, o) {
      if (!mesh.geometry || o.outline === false) return;
      const e = new THREE.LineSegments(new THREE.EdgesGeometry(mesh.geometry, o.edgeAngle ?? 32),
        new THREE.LineBasicMaterial({ color: 0x33363c, transparent: true, opacity: o.opacity < 1 ? 0.12 : 0.3 }));
      e.raycast = () => {}; mesh.add(e);
    }
    function place(m, o = {}) {
      if (o.from && o.to) {
        const a = new THREE.Vector3(...o.from), b = new THREE.Vector3(...o.to);
        m.position.copy(a).add(b).multiplyScalar(0.5);
        const d = b.clone().sub(a); if (d.lengthSq() > 1e-12) m.quaternion.setFromUnitVectors(new THREE.Vector3(0, 1, 0), d.normalize());
      } else {
      const at = o.at || [0, 0, 0]; m.position.set(at[0], at[1], at[2]);
      const ax = o.axis || 'y';
      if (ax === 'x') m.rotation.z = -Math.PI / 2;
      if (ax === 'z') m.rotation.x = Math.PI / 2;
      if (Array.isArray(ax)) { const d = new THREE.Vector3(...ax); if (d.lengthSq() > 1e-12) m.quaternion.setFromUnitVectors(new THREE.Vector3(0, 1, 0), d.normalize()); }
      }
      if (o.rot) { m.rotation.x += o.rot[0] || 0; m.rotation.y += o.rot[1] || 0; m.rotation.z += o.rot[2] || 0; }
      if (o.scale) Array.isArray(o.scale) ? m.scale.set(...o.scale) : m.scale.setScalar(o.scale);
      m.userData.base = m.scale.clone(); m.userData.home = m.position.clone();
      m.traverse(c => { if (c.isMesh) { const see = c.material.transparent; c.castShadow = !see; c.receiveShadow = !see; if (see) c.renderOrder = 2; } });
      (o.parent || world).add(m);
      if (o.hidden) m.visible = false;
      if (m.isMesh) edges(m, o);
      if (o.name) { m.userData.part = o.name; parts.push(m); }
      if ((inkOn && o.ink !== false) || o.ink === true) inkUp(m, o);
      if (o.cut) api.cut(m, Object.assign({ instant: true }, o.cut));
      if (live && o.hidden && !o.parent) ghostUp(m);
      refitSoon();
      return m;
    }
    const mesh = (geo, o) => arrayed(o, oo => place(new THREE.Mesh(geo, mat(oo)), oo));
    // length of a part: its h, or the distance between from and to
    const partLen = (o, d = 1) => (o.from && o.to) ? Math.hypot(o.to[0] - o.from[0], o.to[1] - o.from[1], o.to[2] - o.from[2]) : (o.h ?? d);
    // Arrays, like a modeller's array modifier: copies:{count, step:[x,y,z], turn:[rx,ry,rz]},
    // around:{count, axis:'y'|[x,y,z], center:[x,y,z], arc}, mirror:'x'|['x','z']. Returns one group you can show, label, spin.
    function arrayed(o, make) {
      if (!o.copies && !o.around && !o.mirror) return make(o);
      const g = place(new THREE.Group(), { name: o.name, hidden: o.hidden, parent: o.parent });
      const base = Object.assign({}, o, { parent: g, name: undefined, hidden: false, copies: undefined, around: undefined, mirror: undefined, cut: undefined });
      let items = [make(base)];
      if (o.copies) {
        const c = o.copies, n = Math.min(200, Math.max(1, c.count || 2)), st = c.step || [1, 0, 0], tn = c.turn || [0, 0, 0];
        for (let i = 1; i < n; i++) { const m = make(base); m.position.add(new THREE.Vector3(st[0] * i, st[1] * i, st[2] * i));
          m.rotation.x += tn[0] * i; m.rotation.y += tn[1] * i; m.rotation.z += tn[2] * i; items.push(m); }
      }
      if (o.around) {
        const r = o.around, n = Math.min(240, Math.max(1, r.count || 6)), arc = r.arc ?? Math.PI * 2;
        const axis = r.axis === 'x' ? new THREE.Vector3(1, 0, 0) : r.axis === 'z' ? new THREE.Vector3(0, 0, 1) : Array.isArray(r.axis) ? new THREE.Vector3(...r.axis).normalize() : new THREE.Vector3(0, 1, 0);
        const c = new THREE.Vector3(...(r.center || [0, 0, 0])), gap = Math.abs(arc - Math.PI * 2) < 1e-6 ? arc / n : arc / Math.max(1, n - 1);
        const firsts = items.slice();
        for (let i = 1; i < n; i++) firsts.forEach(f => {
          const m = make(base); m.position.copy(f.position); m.quaternion.copy(f.quaternion); m.scale.copy(f.scale);
          const q = new THREE.Quaternion().setFromAxisAngle(axis, gap * i);
          m.position.sub(c).applyQuaternion(q).add(c); m.quaternion.premultiply(q); items.push(m);
        });
      }
      if (o.mirror) {
        const axes = Array.isArray(o.mirror) ? o.mirror : [o.mirror];
        axes.forEach(a => items.slice().forEach(f => {
          const m = make(base); m.position.copy(f.position); m.rotation.copy(f.rotation); m.scale.copy(f.scale);
          // mirrored by position and turn (no negative scale, so outlines and lighting stay right)
          if (a === 'x') { m.position.x = -m.position.x; m.rotation.y = -m.rotation.y; m.rotation.z = -m.rotation.z; }
          if (a === 'y') { m.position.y = -m.position.y; m.rotation.x = -m.rotation.x; m.rotation.z = -m.rotation.z; }
          if (a === 'z') { m.position.z = -m.position.z; m.rotation.x = -m.rotation.x; m.rotation.y = -m.rotation.y; }
          items.push(m);
        }));
      }
      g.userData.spinEach = !o.around;          // wheels in copies/mirror spin on their own axles
      if (o.cut) api.cut(g, Object.assign({ instant: true }, o.cut));
      return g;
    }
    // ---- general geometry helpers (patch G) ----
    // round the corners of a 2D outline (a rounded edge catches the light: that's most of why a model reads as real)
    function roundCorners(pts, b, closed) {
      if (!b) return pts.map(p => new THREE.Vector2(p[0], p[1]));
      const P = pts.map(p => new THREE.Vector2(p[0], p[1])), out = [];
      for (let i = 0; i < P.length; i++) {
        const prev = P[(i - 1 + P.length) % P.length], cur = P[i], next = P[(i + 1) % P.length];
        if (!closed && (i === 0 || i === P.length - 1)) { out.push(cur.clone()); continue; }
        const d1 = prev.clone().sub(cur), d2 = next.clone().sub(cur), r = Math.min(b, d1.length() * 0.45, d2.length() * 0.45);
        const a = cur.clone().add(d1.normalize().multiplyScalar(r)), c = cur.clone().add(d2.normalize().multiplyScalar(r));
        for (let k = 0; k <= 5; k++) { const t = k / 5, u = 1 - t;
          out.push(new THREE.Vector2(u * u * a.x + 2 * u * t * cur.x + t * t * c.x, u * u * a.y + 2 * u * t * cur.y + t * t * c.y)); }
      }
      return out;
    }
    // a tiny SVG path reader (M L H V C S Q T Z, absolute and relative) -> THREE.Shape(s); A is drawn as a line
    function svgShapes(d, unit = 0.01) {
      const tok = d.match(/[a-zA-Z]|-?\d*\.?\d+(?:e-?\d+)?/g) || []; let i = 0, cmd = '', x = 0, y = 0, sx = 0, sy = 0, cx = 0, cy = 0;
      const shapes = []; let sh = null; const num = () => parseFloat(tok[i++]); const V = (a, b) => [a * unit, -b * unit];
      while (i < tok.length) {
        if (/[a-zA-Z]/.test(tok[i])) cmd = tok[i++];
        const rel = cmd === cmd.toLowerCase(), C = cmd.toUpperCase();
        if (C === 'Z') { if (sh) sh.closePath(); x = sx; y = sy; if (/[a-zA-Z]/.test(tok[i] || 'x') === false) cmd = 'M'; continue; }
        if (C === 'M') { x = (rel ? x : 0) + num(); y = (rel ? y : 0) + num(); sh = new THREE.Shape(); shapes.push(sh); sh.moveTo(...V(x, y)); sx = x; sy = y; cmd = rel ? 'l' : 'L'; continue; }
        if (!sh) { sh = new THREE.Shape(); shapes.push(sh); sh.moveTo(...V(x, y)); }
        if (C === 'L') { x = (rel ? x : 0) + num(); y = (rel ? y : 0) + num(); sh.lineTo(...V(x, y)); }
        else if (C === 'H') { x = (rel ? x : 0) + num(); sh.lineTo(...V(x, y)); }
        else if (C === 'V') { y = (rel ? y : 0) + num(); sh.lineTo(...V(x, y)); }
        else if (C === 'C' || C === 'S') {
          let x1, y1; if (C === 'C') { x1 = (rel ? x : 0) + num(); y1 = (rel ? y : 0) + num(); } else { x1 = 2 * x - cx; y1 = 2 * y - cy; }
          const x2 = (rel ? x : 0) + num(), y2 = (rel ? y : 0) + num(), ex = (rel ? x : 0) + num(), ey = (rel ? y : 0) + num();
          sh.bezierCurveTo(...V(x1, y1), ...V(x2, y2), ...V(ex, ey)); cx = x2; cy = y2; x = ex; y = ey; continue;
        } else if (C === 'Q' || C === 'T') {
          let x1, y1; if (C === 'Q') { x1 = (rel ? x : 0) + num(); y1 = (rel ? y : 0) + num(); } else { x1 = 2 * x - cx; y1 = 2 * y - cy; }
          const ex = (rel ? x : 0) + num(), ey = (rel ? y : 0) + num(); sh.quadraticCurveTo(...V(x1, y1), ...V(ex, ey)); cx = x1; cy = y1; x = ex; y = ey; continue;
        } else if (C === 'A') { num(); num(); num(); num(); num(); x = (rel ? x : 0) + num(); y = (rel ? y : 0) + num(); sh.lineTo(...V(x, y)); }
        else { i++; }
        cx = x; cy = y;
      }
      return shapes;
    }
    // give an open surface a wall thickness (cutaways of shells look solid)
    function solidify(geo, t) {
      let g = geo.index ? geo.toNonIndexed() : geo.clone();
      g.deleteAttribute('uv'); g.deleteAttribute('normal'); g = THREE.mergeVertices(g, 1e-4); g.computeVertexNormals();
      const P = g.getAttribute('position'), N = g.getAttribute('normal'), I = g.index.array, n = P.count;
      const pos = new Float32Array(n * 6);
      for (let i = 0; i < n; i++) for (let k = 0; k < 3; k++) { pos[i * 3 + k] = P.array[i * 3 + k]; pos[(n + i) * 3 + k] = P.array[i * 3 + k] - N.array[i * 3 + k] * t; }
      const idx = [], edges = new Map();
      for (let f = 0; f < I.length; f += 3) {
        const a = I[f], b = I[f + 1], c = I[f + 2]; idx.push(a, b, c, n + a, n + c, n + b);
        [[a, b], [b, c], [c, a]].forEach(([u, v]) => { const k = u < v ? u + '_' + v : v + '_' + u; const e = edges.get(k); e ? e.c++ : edges.set(k, { u, v, c: 1 }); });
      }
      edges.forEach(e => { if (e.c === 1) idx.push(e.u, e.v, n + e.v, e.u, n + e.v, n + e.u); });
      const out = new THREE.BufferGeometry(); out.setAttribute('position', new THREE.BufferAttribute(pos, 3)); out.setIndex(idx); out.computeVertexNormals();
      return out;
    }
    // superellipse ring: n=2 ellipse, 4 rounded box, 10 nearly square
    function superRing(w, h, n, k) {
      const pts = [];
      for (let i = 0; i < k; i++) { const a = i / k * Math.PI * 2, c = Math.cos(a), s = Math.sin(a);
        pts.push([w / 2 * Math.sign(c) * Math.pow(Math.abs(c), 2 / n), h / 2 * Math.sign(s) * Math.pow(Math.abs(s), 2 / n)]); }
      return pts;
    }
    // many thin rods [[a, b, r], ...] as ONE mesh (trusses, lattices, spokes): cheap to draw, outlines still work
    function members(list) {
      const pos = [], nor = [], idx = []; const Y = new THREE.Vector3(0, 1, 0);
      list.forEach(([a, b, r]) => {
        const A = new THREE.Vector3(...a), B = new THREE.Vector3(...b), L = A.distanceTo(B); if (L < 1e-6) return;
        const cg = new THREE.CylinderGeometry(r, r, L, 8, 1, false); const q = new THREE.Quaternion().setFromUnitVectors(Y, B.clone().sub(A).normalize());
        cg.applyMatrix4(new THREE.Matrix4().compose(A.clone().add(B).multiplyScalar(0.5), q, new THREE.Vector3(1, 1, 1)));
        const off = pos.length / 3; pos.push(...cg.getAttribute('position').array); nor.push(...cg.getAttribute('normal').array); cg.index.array.forEach(i => idx.push(i + off));
      });
      const g = new THREE.BufferGeometry(); g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3)); g.setAttribute('normal', new THREE.Float32BufferAttribute(nor, 3)); g.setIndex(idx);
      return g;
    }
    // smooth 1D interpolation through values (Catmull-Rom)
    function smooth(vals, t) {
      const n = vals.length - 1; if (n <= 0) return vals[0]; const f = Math.min(n - 1e-9, Math.max(0, t * n)), i = Math.floor(f), u = f - i;
      const p0 = vals[Math.max(0, i - 1)], p1 = vals[i], p2 = vals[i + 1], p3 = vals[Math.min(n, i + 2)];
      return 0.5 * (2 * p1 + (-p0 + p2) * u + (2 * p0 - 5 * p1 + 4 * p2 - p3) * u * u + (-p0 + 3 * p1 - 3 * p2 + p3) * u * u * u);
    }


    // ---------- the camera: frame the model, enter at an angle, move between views ----------
    const VIEWS = { '3/4': [0.62, 0.42, 0.66], side: [0.3, 0.22, 1], front: [1, 0.22, 0.3], back: [-0.62, 0.38, -0.7],
                    top: [0.01, 1, 0.08], low: [0.7, 0.05, 0.7], 'left': [-0.66, 0.4, 0.64] };
    const look = new THREE.Vector3(), lookTo = new THREE.Vector3();
    let fitR = 3, dist = 10, camDir = new THREE.Vector3(...VIEWS['3/4']).normalize();
    let camFrom = null, camTo = null, camT0 = 0, camDur = 1;
    function fit() {
      const box = new THREE.Box3().setFromObject(world);
      if (box.isEmpty()) return;
      const sph = box.getBoundingSphere(new THREE.Sphere());
      fitR = sph.radius; look.copy(sph.center); lookTo.copy(sph.center);
      floor.position.y = box.min.y - 0.01;
      dist = fitR / Math.sin(THREE.MathUtils.degToRad(cam.fov / 2)) * (opts.margin ?? 0.78) / (opts.zoom || 1);
      if (W / H < 1.2) dist *= 1.2;
      key.target.position.copy(sph.center); key.position.copy(sph.center).add(new THREE.Vector3(-fitR * 1.0, fitR * 4.2, fitR * 1.3));
      rim.target.position.copy(sph.center); rim.position.copy(sph.center).add(new THREE.Vector3(fitR * 1.8, fitR * 1.6, -fitR * 2.6));
      pool.position.set(sph.center.x, box.min.y + 0.002, sph.center.z);
      const span = Math.max(box.max.x - box.min.x, box.max.z - box.min.z);
      pool.scale.set(span * 1.25, Math.max(box.max.z - box.min.z, span * 0.55) * 1.25, 1);
      const sh = key.shadow.camera; sh.left = sh.bottom = -fitR * 2.2; sh.right = sh.top = fitR * 2.2; sh.far = fitR * 12; sh.updateProjectionMatrix();
    }
    function setCam(dir, d, at) { cam.position.copy(at).addScaledVector(dir, d); cam.lookAt(at); }
    // distance at which the model's real box fills ~80% of the frame from this direction (not a loose sphere)
    let worldBox = null, fitAt = null;
    // points on the real surfaces (not the bounding box corners, which are empty space for round shapes)
    let ptsCache = null, ptsAt = -1;
    function surfacePts() {
      let n = 0; world.traverse(() => n++);
      if (ptsCache && ptsAt === n) return ptsCache;
      const out = [];
      world.updateMatrixWorld(true);
      world.traverse(c => {
        if (!c.isMesh || c.userData.isHull || c.userData.isCap || (c.material && c.material.visible === false) || !c.geometry.getAttribute('position')) return;
        const a = c.geometry.getAttribute('position'), step = Math.max(1, Math.floor(a.count / 160));
        for (let i = 0; i < a.count; i += step) out.push(new THREE.Vector3().fromBufferAttribute(a, i).applyMatrix4(c.matrixWorld));
      });
      if (!out.length && worldBox && !worldBox.isEmpty()) for (let i = 0; i < 8; i++) out.push(new THREE.Vector3(i & 1 ? worldBox.max.x : worldBox.min.x, i & 2 ? worldBox.max.y : worldBox.min.y, i & 4 ? worldBox.max.z : worldBox.min.z));
      ptsCache = out; ptsAt = n; return out;
    }
    // the card's free band for the model: below the title (44 px), above the step caption when there is one
    function captionFloor() {
      const capEl = document.getElementById('caption');
      if (capEl && (capEl.textContent.trim() || (capEl.closest && capEl.closest('.has-caption')))) {
        const cr = capEl.getBoundingClientRect(), hr = host.getBoundingClientRect();
        if (cr.height > 0) return Math.min(H, cr.top - hr.top - 4);
      }
      return H;
    }
    function fitDist(dir, at, zoom = 1) {
      if (!worldBox) return dist / zoom;
      const floorPx = captionFloor(), bandC = 1 - (44 + floorPx) / H, bandHalf = (floorPx - 44) / H;
      const save = cam.position.clone(), q = cam.quaternion.clone();
      let d = dist;
      for (let it = 0; it < 3; it++) {
        setCam(dir, d, at); cam.updateMatrixWorld();
        let m = 0;
        const pts = surfacePts();
        let x0 = 1, x1 = -1, y0 = 1, y1 = -1;
        for (const w of pts) { const v = w.clone().project(cam); x0 = Math.min(x0, v.x); x1 = Math.max(x1, v.x); y0 = Math.min(y0, v.y); y1 = Math.max(y1, v.y); }
        if (!pts.length || ![x0, x1, y0, y1].every(Number.isFinite)) break;      // nothing built yet (live): keep the camera as is
        m = Math.max((x1 - x0) / 2 / 0.76, (y1 - y0) / 2 / Math.max(0.3, bandHalf * 0.78));
        // centre the model's on-screen extent (flat things otherwise sit low in the card)
        const tanH = Math.tan(THREE.MathUtils.degToRad(cam.fov / 2)) * d;
        const right = new THREE.Vector3().setFromMatrixColumn(cam.matrixWorld, 0), up = new THREE.Vector3().setFromMatrixColumn(cam.matrixWorld, 1);
        at = at.clone().addScaledVector(right, (x0 + x1) / 2 * tanH * cam.aspect * 0.9).addScaledVector(up, ((y0 + y1) / 2 - bandC) * tanH * 0.9);
        fitAt = at;
        if (m > 0) d *= Math.pow(m, 0.9);
      }
      cam.position.copy(save); cam.quaternion.copy(q);
      const r = Math.max(d, fitR * 0.6) / zoom;
      return Number.isFinite(r) && r > 0 ? r : 10;
    }
    function moveCam(view, o = {}) {
      const dir = (Array.isArray(view) ? new THREE.Vector3(...view) : new THREE.Vector3(...(VIEWS[view] || VIEWS['3/4']))).normalize();
      camFrom = { dir: camDir.clone(), d: cam.position.distanceTo(look), at: look.clone() };
      const fd = o.at ? dist / (o.zoom || 1) * 0.8 : fitDist(dir, lookTo, o.zoom || 1);
      camTo = { dir, d: fd, at: o.at ? o.at.clone() : (fitAt || lookTo).clone() };
      camT0 = performance.now(); camDur = (o.dur ?? 1.3) * 1000;
    }

    const api = {
      THREE, scene: sc, world, camera: cam, renderer, MATS,
      // ---------- simple solids ----------
      box: o => mesh(o.round ? roundBox(o.w || 1, partLen(o), o.d || 1, o.round) : new THREE.BoxGeometry(o.w || 1, partLen(o), o.d || 1), o),
      cylinder: o => {
        const h = partLen(o), rT = o.rTop ?? o.r ?? 0.5, rB = o.rBottom ?? o.r ?? 0.5;
        if (o.bevel && !o.open) {      // rounded rims: a turned outline with soft corners
          const prof = roundCorners([[0, -h / 2], [rB, -h / 2], [rT, h / 2], [0, h / 2]], o.bevel, false);
          return mesh(new THREE.LatheGeometry(prof, o.seg || 64, o.arcStart ?? 0, o.arc ?? Math.PI * 2), Object.assign({ edgeAngle: 50 }, o));
        }
        return mesh(new THREE.CylinderGeometry(rT, rB, h, o.seg || 64, 1, !!o.open, o.arcStart ?? 0, o.arc ?? Math.PI * 2), o);
      },
      cone: o => mesh(o.bevel ? new THREE.LatheGeometry(roundCorners([[0, -partLen(o) / 2], [o.r || 0.5, -partLen(o) / 2], [0, partLen(o) / 2]], o.bevel, false), o.seg || 64)
                              : new THREE.ConeGeometry(o.r || 0.5, partLen(o), o.seg || 64), o),
      // pill shape (fingers, limbs, handles, rollers); with from/to it spans exactly from one end to the other
      capsule: o => { const r = o.r || 0.3; return mesh(new THREE.CapsuleGeometry(r, Math.max(0.001, partLen(o) - (o.from ? 2 * r : 0)), 10, 32), Object.assign({ outline: false }, o)); },
      sphere: o => mesh(new THREE.SphereGeometry(o.r || 0.5, 64, 32, 0, o.arc ?? Math.PI * 2), Object.assign({ outline: false }, o)),
      torus: o => mesh(new THREE.TorusGeometry(o.r || 1, o.tube || 0.2, 24, 96, o.arc ?? Math.PI * 2), Object.assign({ outline: false }, o)),
      // ---------- shaped bodies ----------
      // turned body: profile [[radius, y], ...] spun around y (nozzles, bottles, bells, fuselages, bulbs). arc < 2π = cut open.
      lathe: o => {
        if (!Array.isArray(o.profile) || o.profile.length < 2) { console.warn('lathe needs 2+ profile points; skipped'); return place(new THREE.Group(), o); }
        let g = new THREE.LatheGeometry(roundCorners(o.profile || [[0.5, -0.5], [0.5, 0.5]], o.bevel || 0, false), o.seg || 96, o.arcStart ?? 0, o.arc ?? Math.PI * 2);
        if (o.thick) g = solidify(g, Math.min(o.thick, 2));
        return mesh(g, Object.assign({ outline: false }, o));
      },
      // flat outline pushed into depth: pts [[x,y],...] (wings, fins, brackets, keys, a heart outline), holes [[[x,y]...]]
      extrude: o => {
        // outline as points pts:[[x,y]...] (+holes), or as an SVG path d:'M0 0 C ...' (unit: path units to world, default 0.01)
        let sh;
        if (o.d) { const all = svgShapes(o.d, o.unit ?? 0.01); sh = all[0]; all.slice(1).forEach(h => sh.holes.push(h)); }
        else { sh = new THREE.Shape(roundCorners(o.pts, o.round || 0, true)); (o.holes || []).forEach(h => sh.holes.push(new THREE.Path(h.map(p => new THREE.Vector2(p[0], p[1]))))); }
        const g = new THREE.ExtrudeGeometry(sh, { depth: o.depth ?? 0.2, bevelEnabled: o.bevel !== 0, bevelSize: o.bevel ?? 0.02,
                                                 bevelThickness: o.bevel ?? 0.02, bevelSegments: 3, curveSegments: 24 });
        g.translate(0, 0, -(o.depth ?? 0.2) / 2);
        if (o.d) { g.computeBoundingBox(); const c = g.boundingBox.getCenter(new THREE.Vector3()); g.translate(-c.x, -c.y, 0); }
        return mesh(g, o);
      },
      // bladed rotor (fans, compressors, turbines, propellers): blades in the plane around the axis
      blades: o0 => arrayed(o0, o => {
        const g = new THREE.Group(), n = o.count || 16, r = o.r || 1, r0 = o.inner ?? r * 0.3;
        const len = r - r0, chord = o.chord ?? Math.min(0.5, 2 * Math.PI * r0 / n * 1.3), m = mat(Object.assign({ mat: 'steel' }, o));
        for (let i = 0; i < n; i++) {
          const a = i / n * Math.PI * 2;
          const piv = new THREE.Group(); piv.rotation.y = -a; g.add(piv);
          const b = new THREE.Mesh(new THREE.BoxGeometry(len, o.thick ?? 0.025, chord), m);
          b.position.x = r0 + len / 2; b.rotation.x = o.twist ?? 0.55; piv.add(b); edges(b, { outline: o.outline });
        }
        const hub = new THREE.Mesh(new THREE.CylinderGeometry(r0, r0, (o.hub ?? chord * 1.1), 48), mat(Object.assign({ mat: 'darksteel' }, o, { mat: o.hubMat || 'darksteel' })));
        g.add(hub); edges(hub, o);
        if (o.ring) { const ring = new THREE.Mesh(new THREE.CylinderGeometry(r * 1.02, r * 1.02, chord * 1.1, 72, 1, true), m); g.add(ring); }
        return place(g, o);
      }),
      // toothed gear (watches, gearboxes, bikes): teeth, centre hole, lightening windows
      gear: o => {
        const n = o.teeth || 24, r = o.r || 1, d = o.toothDepth ?? Math.max(0.05, r * 0.1), pts = [];
        for (let i = 0; i < n; i++) {
          const a = i / n * Math.PI * 2, s = Math.PI * 2 / n;
          [[a, r - d], [a + s * 0.18, r], [a + s * 0.5, r], [a + s * 0.68, r - d]].forEach(([q, rr]) => pts.push(new THREE.Vector2(Math.cos(q) * rr, Math.sin(q) * rr)));
        }
        const sh = new THREE.Shape(pts), circ = (cr, cx = 0, cy = 0) => { const p = new THREE.Path(); p.absarc(cx, cy, cr, 0, Math.PI * 2, true); return p; };
        sh.holes.push(circ(o.hole ?? r * 0.12));
        const win = o.windows ?? (r > 0.4 ? 4 : 0);
        for (let i = 0; i < win; i++) { const a = i / win * Math.PI * 2 + 0.4; sh.holes.push(circ(r * 0.2, Math.cos(a) * r * 0.52, Math.sin(a) * r * 0.52)); }
        const h = o.h ?? r * 0.12;
        const g = new THREE.ExtrudeGeometry(sh, { depth: h, bevelEnabled: true, bevelSize: h * 0.12, bevelThickness: h * 0.12, bevelSegments: 2, curveSegments: 20 });
        g.translate(0, 0, -h / 2); g.rotateX(-Math.PI / 2);
        return mesh(g, Object.assign({ mat: 'brass', edgeAngle: 50 }, o));
      },
      // coil spring / helix wire
      spring: o => {
        const r = o.r || 0.3, turns = o.turns || 8, L = o.len || 1.5, pts = [];
        for (let i = 0; i <= turns * 32; i++) { const t = i / (turns * 32), a = t * turns * Math.PI * 2; pts.push(new THREE.Vector3(Math.cos(a) * r, t * L - L / 2, Math.sin(a) * r)); }
        return mesh(new THREE.TubeGeometry(new THREE.CatmullRomCurve3(pts), turns * 48, o.wire || 0.035, 10), Object.assign({ mat: 'steel', outline: false }, o));
      },
      // organic sculpt: overlapping blobs {at, r:[rx,ry,rz], rot} and tubes {from, via, to, r, r2} melt into ONE smooth
      // surface (hearts, lungs, brains, kidneys, animals, fruit, sculpted products). Colours blend between parts;
      // every named part stays clickable and can carry a label.
      organic(o = {}) {
        const P = [], blend = o.blend ?? 0.22;
        const rotInv = r => { const m = new THREE.Matrix4().makeRotationFromEuler(new THREE.Euler(...(r || [0, 0, 0]))).invert().elements; return m; };
        (o.parts || []).forEach(q => {
          const c = new THREE.Color(col(q.color || o.color || 'flesh'));
          if (q.from || q.via) {
            const pts = [q.from, ...(q.via || []), q.to].filter(Boolean).map(v => new THREE.Vector3(...v));
            const cv = pts.length > 2 ? new THREE.CatmullRomCurve3(pts) : null, n = cv ? 6 : 1;
            const r0 = q.r ?? 0.2, r1 = q.r2 ?? r0;
            for (let i = 0; i < n; i++) {
              const a = cv ? cv.getPoint(i / n) : pts[0], b = cv ? cv.getPoint((i + 1) / n) : pts[pts.length - 1];
              P.push({ k: 'cap', a, b, ra: r0 + (r1 - r0) * i / n, rb: r0 + (r1 - r0) * (i + 1) / n, c, name: q.name, grp: q, wall: q.hollow });
            }
          } else {
            const r = Array.isArray(q.r) ? q.r : [q.r ?? 0.5, q.r ?? 0.5, q.r ?? 0.5];
            P.push({ k: 'ell', at: new THREE.Vector3(...(q.at || [0, 0, 0])), r, m: rotInv(q.rot), c, name: q.name, grp: q, wall: q.hollow });
          }
        });
        const tv = new THREE.Vector3(), ab = new THREE.Vector3();
        function dPrim(p, x, y, z) {
          if (p.k === 'ell') {
            let dx = x - p.at.x, dy = y - p.at.y, dz = z - p.at.z; const m = p.m;
            const lx = m[0] * dx + m[4] * dy + m[8] * dz, ly = m[1] * dx + m[5] * dy + m[9] * dz, lz = m[2] * dx + m[6] * dy + m[10] * dz;
            const k0 = Math.hypot(lx / p.r[0], ly / p.r[1], lz / p.r[2]), k1 = Math.hypot(lx / (p.r[0] * p.r[0]), ly / (p.r[1] * p.r[1]), lz / (p.r[2] * p.r[2]));
            return k1 > 1e-9 ? k0 * (k0 - 1) / k1 : -Math.min(...p.r);
          }
          ab.subVectors(p.b, p.a); tv.set(x - p.a.x, y - p.a.y, z - p.a.z);
          const h = Math.max(0, Math.min(1, tv.dot(ab) / Math.max(1e-9, ab.lengthSq())));
          return tv.addScaledVector(ab, -h).length() - (p.ra + (p.rb - p.ra) * h);
        }
        // spatial index: each point only looks at the parts near it (a lung tree has hundreds of segments)
        let G = 1, cmn = null, csz = null, cells = [P], far = 1;
        const cellOf = (x, y, z) => {
          if (G === 1) return cells[0];
          const i = Math.min(G - 1, Math.max(0, Math.floor((x - cmn.x) / csz.x))), j = Math.min(G - 1, Math.max(0, Math.floor((y - cmn.y) / csz.y))),
                k = Math.min(G - 1, Math.max(0, Math.floor((z - cmn.z) / csz.z)));
          return cells[i + G * (j + G * k)];
        };
        function sdf(x, y, z) {
          const L = cellOf(x, y, z);
          if (!L.length) return far;
          let d = 1e9;
          for (const p of L) { const e = dPrim(p, x, y, z); const hh = Math.max(blend - Math.abs(d - e), 0) / blend; d = Math.min(d, e) - hh * hh * blend * 0.25; }
          let carved = false;
          for (const p of L) if (p.wall) { const c = -(dPrim(p, x, y, z) + p.wall); if (c > d) { d = c; carved = true; } }   // hollow parts: carve the cavity
          if (carved) {                                     // solid parts inside a cavity (airways in a lung) come back
            let n = 1e9;
            for (const p of L) if (!p.wall) { const e = dPrim(p, x, y, z); const hh = Math.max(blend * 0.5 - Math.abs(n - e), 0) / (blend * 0.5); n = Math.min(n, e) - hh * hh * blend * 0.125; }
            d = Math.min(d, n);
          }
          return d;
        }
        // grid bounds
        const bb = new THREE.Box3();
        P.forEach(p => { if (p.k === 'ell') { const R = Math.max(...p.r); bb.expandByPoint(p.at.clone().addScalar(R)); bb.expandByPoint(p.at.clone().addScalar(-R)); }
                         else { const R = Math.max(p.ra, p.rb); [p.a, p.b].forEach(v => { bb.expandByPoint(v.clone().addScalar(R)); bb.expandByPoint(v.clone().addScalar(-R)); }); } });
        bb.expandByScalar(blend + 0.08);
        const size = bb.getSize(new THREE.Vector3());
        // work budget: fewer grid points when there are many parts (keeps the card responsive)
        const res = Math.round(Math.min(o.detail || 84, Math.max(40, 84 * Math.pow(60 / Math.max(60, P.length), 0.33)))), h = Math.max(size.x, size.y, size.z) / res;
        if (P.length > 8) {
          G = Math.min(16, Math.max(4, Math.round(Math.cbrt(P.length) * 3)));
          cmn = bb.min.clone(); csz = size.clone().divideScalar(G);
          cells = Array.from({ length: G * G * G }, () => []);
          const pad = blend + 3 * h; far = pad;
          P.forEach(p => {
            const b = new THREE.Box3();
            if (p.k === 'ell') { const R = Math.max(...p.r); b.setFromCenterAndSize(p.at, new THREE.Vector3(R * 2, R * 2, R * 2)); }
            else { const R = Math.max(p.ra, p.rb); b.setFromPoints([p.a, p.b]); b.expandByScalar(R); }
            b.expandByScalar(pad);
            const lo = [b.min.x, b.min.y, b.min.z].map((v, a) => Math.max(0, Math.floor((v - cmn.getComponent(a)) / csz.getComponent(a))));
            const hi = [b.max.x, b.max.y, b.max.z].map((v, a) => Math.min(G - 1, Math.floor((v - cmn.getComponent(a)) / csz.getComponent(a))));
            for (let k = lo[2]; k <= hi[2]; k++) for (let j = lo[1]; j <= hi[1]; j++) for (let i = lo[0]; i <= hi[0]; i++) cells[i + G * (j + G * k)].push(p);
          });
        }
        const nx = Math.ceil(size.x / h) + 2, ny = Math.ceil(size.y / h) + 2, nz = Math.ceil(size.z / h) + 2, mn = bb.min;
        const tS = performance.now();
        P.forEach(p => { if (p.wall) p.wall = Math.max(p.wall, h * 1.7); });           // walls thinner than the grid break up
        const V = new Float32Array(nx * ny * nz), id = (i, j, k) => i + nx * (j + ny * k);
        for (let k = 0; k < nz; k++) for (let j = 0; j < ny; j++) for (let i = 0; i < nx; i++) V[id(i, j, k)] = sdf(mn.x + i * h, mn.y + j * h, mn.z + k * h);
        // surface nets: one vertex per cell the surface passes through, quads across every crossing grid edge
        const cid = (i, j, k) => i + (nx - 1) * (j + (ny - 1) * k), vi = new Int32Array((nx - 1) * (ny - 1) * (nz - 1)).fill(-1);
        const pos = [], E = [[0, 1], [2, 3], [4, 5], [6, 7], [0, 2], [1, 3], [4, 6], [5, 7], [0, 4], [1, 5], [2, 6], [3, 7]];
        const cv = new Float32Array(8);
        for (let k = 0; k < nz - 1; k++) for (let j = 0; j < ny - 1; j++) for (let i = 0; i < nx - 1; i++) {
          let mask = 0;
          for (let c = 0; c < 8; c++) { cv[c] = V[id(i + (c & 1), j + ((c >> 1) & 1), k + ((c >> 2) & 1))]; if (cv[c] < 0) mask |= 1 << c; }
          if (mask === 0 || mask === 255) continue;
          let sx = 0, sy = 0, sz = 0, n = 0;
          for (const [a, b] of E) {
            if ((cv[a] < 0) === (cv[b] < 0)) continue;
            const t = cv[a] / (cv[a] - cv[b]);
            sx += (a & 1) + t * ((b & 1) - (a & 1)); sy += ((a >> 1) & 1) + t * (((b >> 1) & 1) - ((a >> 1) & 1)); sz += ((a >> 2) & 1) + t * (((b >> 2) & 1) - ((a >> 2) & 1)); n++;
          }
          vi[cid(i, j, k)] = pos.length / 3;
          pos.push(mn.x + (i + sx / n) * h, mn.y + (j + sy / n) * h, mn.z + (k + sz / n) * h);
        }
        const idx = [];
        const quad = (c0, c1, c2, c3, flip) => { const q = [vi[c0], vi[c1], vi[c2], vi[c3]]; if (q.some(v => v < 0)) return;
          if (flip) idx.push(q[0], q[1], q[2], q[0], q[2], q[3]); else idx.push(q[0], q[2], q[1], q[0], q[3], q[2]); };
        for (let k = 1; k < nz - 1; k++) for (let j = 1; j < ny - 1; j++) for (let i = 0; i < nx - 1; i++) {      // x edges
          const a = V[id(i, j, k)] < 0, b = V[id(i + 1, j, k)] < 0; if (a === b) continue;
          quad(cid(i, j - 1, k - 1), cid(i, j, k - 1), cid(i, j, k), cid(i, j - 1, k), a);
        }
        for (let k = 1; k < nz - 1; k++) for (let j = 0; j < ny - 1; j++) for (let i = 1; i < nx - 1; i++) {      // y edges
          const a = V[id(i, j, k)] < 0, b = V[id(i, j + 1, k)] < 0; if (a === b) continue;
          quad(cid(i - 1, j, k - 1), cid(i - 1, j, k), cid(i, j, k), cid(i, j, k - 1), a);
        }
        for (let k = 0; k < nz - 1; k++) for (let j = 1; j < ny - 1; j++) for (let i = 1; i < nx - 1; i++) {      // z edges
          const a = V[id(i, j, k)] < 0, b = V[id(i, j, k + 1)] < 0; if (a === b) continue;
          quad(cid(i - 1, j - 1, k), cid(i, j - 1, k), cid(i, j, k), cid(i - 1, j, k), a);
        }
        // normals from the field, colours blended from the nearest parts
        const nv = pos.length / 3, nrm = new Float32Array(nv * 3), clr = new Float32Array(nv * 3), e = h * 0.5;
        for (let v = 0; v < nv; v++) {
          const x = pos[v * 3], y = pos[v * 3 + 1], z = pos[v * 3 + 2];
          const g = [sdf(x + e, y, z) - sdf(x - e, y, z), sdf(x, y + e, z) - sdf(x, y - e, z), sdf(x, y, z + e) - sdf(x, y, z - e)], gl = Math.hypot(...g) || 1;
          nrm[v * 3] = g[0] / gl; nrm[v * 3 + 1] = g[1] / gl; nrm[v * 3 + 2] = g[2] / gl;
          const NP = cellOf(x, y, z).length ? cellOf(x, y, z) : P;
          const ds = NP.map(p => dPrim(p, x, y, z)), dm = Math.min(...ds); let r = 0, gg = 0, b = 0, W = 0;
          ds.forEach((d, i) => { const w = Math.exp(-(d - dm) / (blend * 0.35 + 1e-4)); r += NP[i].c.r * w; gg += NP[i].c.g * w; b += NP[i].c.b * w; W += w; });
          clr[v * 3] = r / W; clr[v * 3 + 1] = gg / W; clr[v * 3 + 2] = b / W;
        }
        // check winding against the field normal once, flip all if needed
        if (idx.length >= 3) {
          const A = new THREE.Vector3().fromArray(pos, idx[0] * 3), B = new THREE.Vector3().fromArray(pos, idx[1] * 3), C = new THREE.Vector3().fromArray(pos, idx[2] * 3);
          const fn = B.sub(A).cross(C.sub(A)), vn = new THREE.Vector3().fromArray(nrm, idx[0] * 3);
          if (fn.dot(vn) < 0) for (let t = 0; t < idx.length; t += 3) { const s0 = idx[t + 1]; idx[t + 1] = idx[t + 2]; idx[t + 2] = s0; }
        }
        console.log('organic ms', Math.round(performance.now() - tS), 'verts', nv, 'parts', P.length, 'grid', G);
        const geo = new THREE.BufferGeometry();
        geo.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
        geo.setAttribute('normal', new THREE.BufferAttribute(nrm, 3));
        geo.setAttribute('color', new THREE.BufferAttribute(clr, 3));
        geo.setIndex(idx);
        const m = mat(Object.assign({ mat: 'flesh' }, o, { color: undefined }));
        m.color.set(0xffffff); m.vertexColors = true; m.map = null; m.side = THREE.FrontSide;
        const meshO = new THREE.Mesh(geo, m);
        meshO.userData.capColor = col(o.capColor || (P[0] ? '#' + P[0].c.getHexString() : 'muscle'));
        const out = place(meshO, Object.assign({ outline: false }, o, { cut: undefined, name: o.name }));
        // clickable, labelable parts: an invisible box around each named part
        const named = new Map(), skel = new Map();
        P.forEach(p => { if (!p.name) return;
          const k = skel.get(p.name) || []; skel.set(p.name, k);
          if (p.k === 'ell') k.push({ p: p.at.clone(), R: Math.max(...p.r) });
          else { k.push({ p: p.a.clone().lerp(p.b, 0.5), R: Math.max(p.ra, p.rb) }); }
          const b = named.get(p.name) || new THREE.Box3();
          if (p.k === 'ell') { const R = Math.max(...p.r) * 0.8; b.expandByPoint(p.at.clone().addScalar(R)); b.expandByPoint(p.at.clone().addScalar(-R)); }
          else { const R = Math.max(p.ra, p.rb); [p.a, p.b].forEach(v => { b.expandByPoint(v.clone().addScalar(R)); b.expandByPoint(v.clone().addScalar(-R)); }); }
          named.set(p.name, b); });
        out.parts = {};
        named.forEach((b, name) => {
          const sz = b.getSize(new THREE.Vector3()), ctr = b.getCenter(new THREE.Vector3());
          const px = new THREE.Mesh(new THREE.BoxGeometry(sz.x, sz.y, sz.z), new THREE.MeshBasicMaterial({ visible: false }));
          px.position.copy(ctr); px.userData.isCap = true; px.userData.part = name; px.raycast = () => {}; px.castShadow = false;
          // where this part really is (in the proxy's own space): labels aim at the surface over these points
          px.userData.skel = (skel.get(name) || []).map(q => ({ p: q.p.clone().sub(ctr), R: q.R }));
          px.userData.surface = meshO;
          meshO.add(px); parts.push(px); out.parts[name] = px;
        });
        if (o.cut) api.cut(out, Object.assign({ instant: true }, o.cut));
        return out;
      },
      // ---------- electronics & product kit: real-looking components (units: 1 = 10 mm) ----------
      // a printed circuit board: rounded, with mounting holes, gold pads and faint traces. Returns the board mesh.
      board(o = {}) {
        const w = o.w || 8.5, d = o.d || 5.6, h = o.h || 0.14, r = o.corner ?? 0.3;
        const sh = new THREE.Shape(), x = -w / 2, y = -d / 2;
        sh.moveTo(x + r, y); sh.lineTo(x + w - r, y); sh.quadraticCurveTo(x + w, y, x + w, y + r); sh.lineTo(x + w, y + d - r);
        sh.quadraticCurveTo(x + w, y + d, x + w - r, y + d); sh.lineTo(x + r, y + d); sh.quadraticCurveTo(x, y + d, x, y + d - r);
        sh.lineTo(x, y + r); sh.quadraticCurveTo(x, y, x + r, y);
        (o.holes || []).forEach(([hx, hz]) => { const pth = new THREE.Path(); pth.absarc(hx, -hz, o.holeR || 0.14, 0, Math.PI * 2, true); sh.holes.push(pth); });
        const g = new THREE.ExtrudeGeometry(sh, { depth: h, bevelEnabled: false, curveSegments: 16 });
        g.rotateX(-Math.PI / 2); g.translate(0, -h / 2, 0);
        // top texture: solder mask colour, traces, pads (planar UV from x/z)
        const cv = document.createElement('canvas'); cv.width = 1024; cv.height = Math.round(1024 * d / w);
        const c2 = cv.getContext('2d'), base = '#' + new THREE.Color(col(o.color || 'pcb')).getHexString();
        c2.fillStyle = base; c2.fillRect(0, 0, cv.width, cv.height);
        c2.strokeStyle = 'rgba(190,240,190,0.16)'; c2.lineWidth = 2.2;
        let seed = 7; const rnd = () => (seed = (seed * 9301 + 49297) % 233280) / 233280;
        for (let i = 0; i < (o.traces ?? 70); i++) {
          let px = rnd() * cv.width, py = rnd() * cv.height; c2.beginPath(); c2.moveTo(px, py);
          for (let k = 0; k < 3; k++) { if (rnd() < 0.5) px += (rnd() - 0.5) * 300; else py += (rnd() - 0.5) * 200; c2.lineTo(px, py); }
          c2.stroke();
        }
        c2.fillStyle = '#d9b45a';
        (o.holes || []).forEach(([hx, hz]) => { c2.beginPath(); c2.arc((hx / w + 0.5) * cv.width, (hz / d + 0.5) * cv.height, (o.holeR || 0.14) * 1.9 / w * cv.width, 0, 7); c2.fill(); });
        if (o.text) { c2.fillStyle = 'rgba(255,255,255,0.85)'; c2.font = '600 34px -apple-system, Helvetica'; c2.fillText(o.text, 30, cv.height - 30); }
        const tex = new THREE.CanvasTexture(cv); tex.colorSpace = THREE.SRGBColorSpace; tex.anisotropy = 8;
        const pos = g.getAttribute('position'), uv = new Float32Array(pos.count * 2);
        for (let i = 0; i < pos.count; i++) { uv[i * 2] = pos.getX(i) / w + 0.5; uv[i * 2 + 1] = 1 - (pos.getZ(i) / d + 0.5); }
        g.setAttribute('uv', new THREE.BufferAttribute(uv, 2));
        const m = mat(Object.assign({ mat: 'pcb' }, o)); m.map = tex; m.color.set(0xffffff); m.roughness = 0.5; m.clearcoat = 0.3;
        return place(new THREE.Mesh(g, m), Object.assign({ edgeAngle: 60 }, o));
      },
      // pin header: black plastic strip with gold pins (GPIO, jumpers). pins = total, rows = 1|2, axis along x
      header(o = {}) {
        const rows = o.rows || 2, n = Math.ceil((o.pins || 40) / rows), p = o.pitch || 0.254, L = n * p, W = rows * p;
        const grp = new THREE.Group();
        const base = new THREE.Mesh(new THREE.BoxGeometry(L, 0.25, W), mat({ mat: 'chip' })); base.position.y = 0.125; grp.add(base);
        const pinG = new THREE.BoxGeometry(0.064, 0.6, 0.064), pinM = mat({ mat: 'gold' });
        const im = new THREE.InstancedMesh(pinG, pinM, n * rows), M4 = new THREE.Matrix4(); let k = 0;
        for (let i = 0; i < n; i++) for (let j = 0; j < rows; j++) { M4.makeTranslation(-L / 2 + p / 2 + i * p, 0.32, -W / 2 + p / 2 + j * p); im.setMatrixAt(k++, M4); }
        im.userData.isCap = true; im.castShadow = true; grp.add(im);
        return place(grp, Object.assign({ ink: false }, o));
      },
      // a connector/port: 'usb-a' | 'usb-a2' (stacked pair) | 'usb3' (blue) | 'ethernet' | 'usb-c' | 'hdmi' | 'micro-hdmi' | 'audio' | 'ffc' | 'sd'
      // its open face points +x unless rot is given; sits on y=0
      port(o = {}) {
        const t = o.type || 'usb-a', grp = new THREE.Group(), metal = mat({ mat: 'aluminium' }), dark = mat({ mat: 'chip' });
        const box = (w, h, d, m, x = 0, y = 0, z = 0) => { const b = new THREE.Mesh(new THREE.BoxGeometry(w, h, d), m); b.position.set(x, y, z); grp.add(b); return b; };
        if (t === 'usb-a' || t === 'usb-a2' || t === 'usb3') {
          const stack = t === 'usb-a' ? 1 : 2, H = stack === 2 ? 1.6 : 0.75, tongue = mat({ mat: 'plastic', color: t === 'usb3' || o.blue ? 0x2f6fd6 : 0x1c1d20 });
          box(1.75, H, 1.45, metal, 0, H / 2, 0);
          for (let i = 0; i < stack; i++) { const y = stack === 2 ? 0.42 + i * 0.78 : H / 2; box(0.05, 0.52, 1.25, dark, 0.86, y, 0); box(0.9, 0.14, 1.05, tongue, 0.45, y - 0.08, 0); }
        } else if (t === 'ethernet') {
          box(2.1, 1.35, 1.6, metal, 0, 0.675, 0); box(0.05, 0.85, 1.2, dark, 1.03, 0.6, 0);
          box(0.06, 0.12, 0.22, mat({ mat: 'glow', color: 0x7fe07f }), 1.05, 1.16, -0.45); box(0.06, 0.12, 0.22, mat({ mat: 'glow' }), 1.05, 1.16, 0.45);
        } else if (t === 'usb-c') {
          const shell = new THREE.Mesh(new THREE.BoxGeometry(0.75, 0.32, 0.9), metal); shell.position.set(0, 0.16, 0); grp.add(shell);
          box(0.04, 0.18, 0.7, dark, 0.38, 0.16, 0);
        } else if (t === 'hdmi' || t === 'micro-hdmi') {
          const k = t === 'hdmi' ? 1 : 0.5, sh = new THREE.Shape([[0, 0], [1.45, 0], [1.45, 0.38], [1.25, 0.55], [0.2, 0.55], [0, 0.38]].map(([a, b]) => new THREE.Vector2(a * k - 0.725 * k, b * k)));
          const g = new THREE.ExtrudeGeometry(sh, { depth: 1.1 * k, bevelEnabled: false }); g.rotateY(Math.PI / 2); g.translate(-0.55 * k, 0, 0);
          const m = new THREE.Mesh(g, metal); grp.add(m); box(0.04, 0.32 * k, 1.1 * k, dark, 0.56 * k, 0.28 * k, 0);
        } else if (t === 'audio') {
          box(1.2, 0.6, 0.65, dark, 0, 0.3, 0);
          const cyl = new THREE.Mesh(new THREE.CylinderGeometry(0.28, 0.28, 0.25, 24), dark); cyl.rotation.z = Math.PI / 2; cyl.position.set(0.7, 0.3, 0); grp.add(cyl);
        } else if (t === 'ffc') {
          box(0.35, 0.28, 2.2, mat({ mat: 'plastic' }), 0, 0.14, 0); box(0.18, 0.1, 2.25, dark, 0.12, 0.31, 0);
        } else if (t === 'sd') {
          box(1.3, 0.18, 1.2, metal, 0, 0.09, 0);
        }
        grp.children.forEach(c => edges(c, { opacity: 1 }));
        return place(grp, Object.assign({ ink: false }, o));
      },
      // an IC: black (or lid:true = metal heat spreader) with its marking printed on top; legs: 'qfn' | 'qfp' | 'dip' | 'none'
      chip(o = {}) {
        const w = o.w || 1.2, d = o.d || 1.2, h = o.h || 0.14, grp = new THREE.Group();
        const cv = document.createElement('canvas'); cv.width = 256; cv.height = Math.max(64, Math.round(256 * d / w));
        const c2 = cv.getContext('2d'); c2.fillStyle = o.lid ? '#b9bdc4' : '#1d1e22'; c2.fillRect(0, 0, cv.width, cv.height);
        if (o.lid) { c2.fillStyle = '#c9cdd3'; c2.fillRect(10, 10, cv.width - 20, cv.height - 20); }
        c2.fillStyle = o.lid ? '#3a3d44' : '#9a9da4'; c2.textAlign = 'center';
        const lines = String(o.label || '').split('\n'); const fs = Math.min(44, cv.width / Math.max(4, Math.max(...lines.map(l => l.length)) * 0.62));
        c2.font = `600 ${fs}px Helvetica, Arial`; lines.forEach((l, i) => c2.fillText(l, cv.width / 2, cv.height / 2 + (i - (lines.length - 1) / 2) * fs * 1.15 + fs * 0.35));
        c2.beginPath(); c2.arc(18, 18, 6, 0, 7); c2.fillStyle = o.lid ? '#9da1a8' : '#33353a'; c2.fill();
        const tex = new THREE.CanvasTexture(cv); tex.colorSpace = THREE.SRGBColorSpace; tex.anisotropy = 8;
        const top = mat({ mat: o.lid ? 'aluminium' : 'chip' }); top.map = tex; top.color.set(0xffffff);
        const side = mat({ mat: o.lid ? 'aluminium' : 'chip' });
        const body = new THREE.Mesh(new THREE.BoxGeometry(w, h, d), [side, side, top, side, side, side]); body.position.y = h / 2; grp.add(body);
        const legs = o.legs || 'none';
        if (legs === 'qfp' || legs === 'dip') {
          const n = Math.max(4, Math.round((legs === 'dip' ? w : Math.max(w, d)) / 0.12)), legM = mat({ mat: 'steel' });
          const lg = new THREE.BoxGeometry(0.05, 0.03, 0.18), im = new THREE.InstancedMesh(lg, legM, legs === 'dip' ? n * 2 : n * 4), M4 = new THREE.Matrix4(), q = new THREE.Quaternion(); let k = 0;
          for (let i = 0; i < n; i++) {
            const u = -w / 2 + (i + 0.5) * w / n, v = -d / 2 + (i + 0.5) * d / n;
            [[u, -d / 2 - 0.08, 0], [u, d / 2 + 0.08, 0]].forEach(([a, b]) => { M4.compose(new THREE.Vector3(a, 0.02, b), q.identity(), new THREE.Vector3(1, 1, 1)); im.setMatrixAt(k++, M4); });
            if (legs === 'qfp') [[-w / 2 - 0.08, v], [w / 2 + 0.08, v]].forEach(([a, b]) => { M4.compose(new THREE.Vector3(a, 0.02, b), q.setFromAxisAngle(new THREE.Vector3(0, 1, 0), Math.PI / 2), new THREE.Vector3(1, 1, 1)); im.setMatrixAt(k++, M4); });
          }
          im.count = k; im.userData.isCap = true; grp.add(im);
        }
        return place(grp, Object.assign({ ink: o.ink ?? true }, o));
      },
      // many tiny surface-mount parts scattered in an area [x0,z0,x1,z1] (capacitors, resistors) for realism
      smd(o = {}) {
        const [x0, z0, x1, z1] = o.area || [-1, -1, 1, 1], n = o.count || 40, grp = new THREE.Group();
        let seed = o.seed || 3; const rnd = () => (seed = (seed * 9301 + 49297) % 233280) / 233280;
        const kinds = [[0.16, 0.07, 0.08, 'chip'], [0.16, 0.08, 0.09, 'ceramic'], [0.2, 0.1, 0.12, 'chip'], [0.12, 0.06, 0.06, 'bone']];
        kinds.forEach(([a, b, c, m], ki) => {
          const im = new THREE.InstancedMesh(new THREE.BoxGeometry(a, b, c), mat({ mat: m === 'bone' ? 'bone' : m, color: m === 'ceramic' ? 0xb08a5a : undefined }), n);
          const M4 = new THREE.Matrix4(), q = new THREE.Quaternion(); let k = 0;
          for (let i = 0; i < n; i++) { if (Math.floor(rnd() * kinds.length) !== ki) continue;
            M4.compose(new THREE.Vector3(x0 + rnd() * (x1 - x0), b / 2, z0 + rnd() * (z1 - z0)), q.setFromAxisAngle(new THREE.Vector3(0, 1, 0), rnd() < 0.5 ? 0 : Math.PI / 2), new THREE.Vector3(1, 1, 1));
            im.setMatrixAt(k++, M4); }
          im.count = k; im.userData.isCap = true; grp.add(im);
        });
        return place(grp, Object.assign({ ink: false }, o));
      },
      // finned heatsink
      heatsink(o = {}) {
        const w = o.w || 1.6, d = o.d || 1.6, h = o.h || 0.7, n = o.fins || 9, grp = new THREE.Group(), m = mat({ mat: o.mat || 'aluminium' });
        const base = new THREE.Mesh(new THREE.BoxGeometry(w, 0.12, d), m); base.position.y = 0.06; grp.add(base);
        for (let i = 0; i < n; i++) { const f = new THREE.Mesh(new THREE.BoxGeometry(w * 0.9 / n * 0.45, h, d), m); f.position.set(-w * 0.45 + (i + 0.5) * w * 0.9 / n, 0.12 + h / 2, 0); grp.add(f); }
        return place(grp, Object.assign({ ink: false }, o));
      },
      // flat ribbon cable along a path (camera / display cables)
      ribbon(o = {}) {
        const pts = (o.pts || [[0, 0, 0], [0, 1, 0]]).map(p => new THREE.Vector3(...p)), cv = new THREE.CatmullRomCurve3(pts), W = o.w || 0.8, N = 60;
        const pos = [], idx = [], up = new THREE.Vector3(...(o.across || [0, 0, 1]));
        for (let i = 0; i <= N; i++) { const p = cv.getPointAt(i / N); pos.push(p.x - up.x * W / 2, p.y - up.y * W / 2, p.z - up.z * W / 2, p.x + up.x * W / 2, p.y + up.y * W / 2, p.z + up.z * W / 2);
          if (i < N) idx.push(i * 2, i * 2 + 1, i * 2 + 2, i * 2 + 1, i * 2 + 3, i * 2 + 2); }
        const g = new THREE.BufferGeometry(); g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3)); g.setIndex(idx); g.computeVertexNormals();
        const m = mat({ color: o.color ?? 0xd9a441, roughness: 0.6 }); m.side = THREE.DoubleSide;
        return place(new THREE.Mesh(g, m), Object.assign({ ink: false, outline: false }, o, { at: [0, 0, 0] }));
      },
      // ---------- flows ----------
      tube(points, o = {}) {
        const curve = new THREE.CatmullRomCurve3(points.map(p => new THREE.Vector3(p[0], p[1], p[2])), !!o.closed);
        const m = mesh(new THREE.TubeGeometry(curve, 160, o.r || 0.06, 16, !!o.closed), Object.assign({ outline: false }, o, { color: o.color || 'blue' }));
        m.userData.curve = curve; return m;
      },
      // a fat 3D arrow (airflow, force, current): straight from→to, or curved through via points; semi-clear by default
      arrow(o = {}) {
        const pts = [o.from || [0, 0, 0], ...(o.via || []), o.to || [1, 0, 0]].map(p => new THREE.Vector3(...p));
        const curve = new THREE.CatmullRomCurve3(pts), r = o.r || 0.07, head = r * 3.2;
        const AC = { blue: 0x3f86d8, orange: 0xf07a1e, red: 0xe04a3a, green: 0x2fa060, purple: 0x7a5fe0, yellow: 0xe8b41c };
        const mm = mat(Object.assign({ opacity: 0.78 }, o, { color: AC[o.color || 'blue'] ?? col(o.color) })); mm.emissive = new THREE.Color(AC[o.color || 'blue'] ?? col(o.color)); mm.emissiveIntensity = 0.25;
        const g = new THREE.Group();
        const L = curve.getLength(), u = Math.max(0, 1 - head * 1.6 / L);
        const shaft = new THREE.Mesh(new THREE.TubeGeometry(new THREE.CatmullRomCurve3(curve.getSpacedPoints(40).filter((_, i) => i <= 40 * u)), 80, r, 14), mm);
        const tip = curve.getPointAt(1), tan = curve.getTangentAt(1);
        const cone = new THREE.Mesh(new THREE.ConeGeometry(head, head * 1.7, 32), mm);
        cone.position.copy(tip).addScaledVector(tan, -head * 0.85);
        cone.quaternion.setFromUnitVectors(new THREE.Vector3(0, 1, 0), tan);
        g.add(shaft, cone);
        g.userData.grow = true;
        return place(g, Object.assign({}, o, { at: [0, 0, 0], from: undefined, to: undefined, via: undefined }));   // path already built in world space
      },
      flow(tubeMesh, o = {}) {
        const curve = tubeMesh.userData.curve, n = o.count || 12, dots = [];
        for (let i = 0; i < n; i++) {
          const d = new THREE.Mesh(new THREE.SphereGeometry(o.size || 0.06, 14, 10), new THREE.MeshBasicMaterial({ color: col(o.color || 'blue') }));
          tubeMesh.parent.add(d); dots.push(d);
        }
        const f = { curve, dots, speed: o.speed || 0.2, on: !o.hidden, host: tubeMesh };
        dots.forEach(d => d.visible = f.on); flows.push(f); return f;
      },
      group(o = {}) { return place(new THREE.Group(), o); },
      // a sheet from a function fn(u, v) -> [x, y, z], u and v in 0..1 (hulls, canopies, terrain, leaves, waves); thick for a wall
      surface(fn, o = {}) {
        const nu = Math.min(160, o.segments || 64), nv = Math.min(80, o.rows || 24), pos = [], idx = [];
        for (let j = 0; j <= nv; j++) for (let i = 0; i <= nu; i++) { const p = fn(i / nu, j / nv) || [0, 0, 0]; pos.push(+p[0] || 0, +p[1] || 0, +p[2] || 0); }
        for (let j = 0; j < nv; j++) for (let i = 0; i < nu; i++) { const a = j * (nu + 1) + i, b = a + 1, c = a + nu + 1, d = c + 1; idx.push(a, c, b, b, c, d); }
        let g = new THREE.BufferGeometry(); g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3)); g.setIndex(idx); g.computeVertexNormals();
        if (o.thick) g = solidify(g, Math.min(o.thick, 2));
        return mesh(g, Object.assign({ outline: false }, o));
      },
      // LOFT: a smooth body swept through cross-sections (car bodies, boats, planes, fish, animal bodies, bottles lying down,
      // bananas, shoes). sections:[{at:[x,y,z], w, h, round}] in order along the body; round 2 = oval, 4 = rounded box, 8 = boxy.
      // caps:true closes both ends. The path through the 'at' points can curve.
      loft(o = {}) {
        const S = o.sections || [{ at: [-1, 0, 0], w: 0.5, h: 0.5 }, { at: [1, 0, 0], w: 0.5, h: 0.5 }];
        const curve = new THREE.CatmullRomCurve3(S.map(q => new THREE.Vector3(...q.at)), false, 'centripetal');
        const along = Math.min(240, o.steps || 96), K = Math.min(96, o.around || 48), pos = [], idx = [];
        const W = S.map(q => q.w ?? 0.5), Hh = S.map(q => q.h ?? q.w ?? 0.5), R = S.map(q => q.round ?? 2.5), up0 = new THREE.Vector3(...(o.up || [0, 1, 0]));
        for (let j = 0; j <= along; j++) {
          const t = j / along, c = curve.getPointAt(t), tan = curve.getTangentAt(t).normalize();
          let side = new THREE.Vector3().crossVectors(up0, tan); if (side.lengthSq() < 1e-6) side.set(0, 0, 1); side.normalize();
          const up = new THREE.Vector3().crossVectors(tan, side).normalize();
          const w = Math.max(1e-4, smooth(W, t)), h = Math.max(1e-4, smooth(Hh, t)), n = Math.max(1.2, smooth(R, t));
          superRing(w, h, n, K).forEach(([a, b]) => { const p = c.clone().addScaledVector(side, a).addScaledVector(up, b); pos.push(p.x, p.y, p.z); });
        }
        for (let j = 0; j < along; j++) for (let i = 0; i < K; i++) { const a = j * K + i, b = j * K + (i + 1) % K, c = a + K, d = b + K; idx.push(a, b, c, b, d, c); }
        if (o.caps !== false) [0, along].forEach((j, e) => {
          const ctr = curve.getPointAt(e ? 1 : 0), ci = pos.length / 3; pos.push(ctr.x, ctr.y, ctr.z);
          for (let i = 0; i < K; i++) { const a = j * K + i, b = j * K + (i + 1) % K; e ? idx.push(ci, a, b) : idx.push(ci, b, a); }
        });
        const g = new THREE.BufferGeometry(); g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3)); g.setIndex(idx); g.computeVertexNormals();
        return mesh(g, Object.assign({ outline: false }, o, { at: o.at || [0, 0, 0] }));
      },
      // simple motions: bob:{amount, period}, orbit:{center:[..], axis, period}, path:{points:[[..]..], period, once}, pulse:{amount, period}
      // TRUSS: a lattice beam of thin members from one point to another (bridges, cranes, pylons, roof trusses).
      // {from, to, width, depth (0 = flat), bays, style:'warren'|'x'|'pratt', r (member radius), mat}
      truss(o = {}) {
        const L = partLen(o, 4), w = o.width ?? 0.4, d = o.depth ?? w, bays = Math.max(1, o.bays || Math.round(L / Math.max(0.2, w))), r = o.r ?? Math.max(0.008, w * 0.04);
        const st = o.style || 'warren', M = [], y0 = -L / 2, step = L / bays;
        const corners = d > 0 ? [[-w / 2, -d / 2], [w / 2, -d / 2], [w / 2, d / 2], [-w / 2, d / 2]] : [[-w / 2, 0], [w / 2, 0]];
        corners.forEach(c => M.push([[c[0], y0, c[1]], [c[0], -y0, c[1]], r * 1.4]));                 // chords
        const faces = d > 0 ? [[0, 1], [1, 2], [2, 3], [3, 0]] : [[0, 1]];
        for (let i = 0; i <= bays; i++) { const y = y0 + i * step;
          faces.forEach(([a, b]) => M.push([[corners[a][0], y, corners[a][1]], [corners[b][0], y, corners[b][1]], r]));   // rungs
          if (i < bays) faces.forEach(([a, b], fi) => { const y2 = y + step, A = corners[a], B = corners[b];
            const flip = st === 'warren' ? (i + fi) % 2 : 0;
            if (st === 'x' || st === 'pratt' || !flip) M.push([[A[0], y, A[1]], [B[0], y2, B[1]], r]);
            if (st === 'x' || (st === 'warren' && flip)) M.push([[B[0], y, B[1]], [A[0], y2, A[1]], r]); });
        }
        return arrayed(o, oo => place(new THREE.Mesh(members(M), mat(Object.assign({ mat: 'steel' }, oo))), Object.assign({ edges: false }, oo)));
      },
      // LATTICE TOWER: 4 curved legs tied by rings and X-bracing (Eiffel Tower, pylons, masts, radio towers).
      // {h, base (width at the ground), top (width at the top), curve (1 straight .. 3 strong flare), levels, decks:[0.2, 0.5], r, mat, at}
      lattice(o = {}) {
        const h = o.h || 4, base = o.base ?? 2, top = o.top ?? 0.2, k = o.curve ?? 2, lv = Math.max(2, o.levels || 14), r = o.r ?? Math.max(0.01, base * 0.012), M = [];
        const half = t => (top + (base - top) * Math.pow(1 - t, k)) / 2, Y = t => t * h;
        const C = (t, i) => { const s = half(t), sx = i === 0 || i === 3 ? -1 : 1, sz = i < 2 ? -1 : 1; return [sx * s, Y(t), sz * s]; };
        for (let j = 0; j < lv; j++) { const t0 = j / lv, t1 = (j + 1) / lv;
          for (let i = 0; i < 4; i++) M.push([C(t0, i), C(t1, i), r * (1.6 - t0 * 0.8)]);                                     // legs
          for (let i = 0; i < 4; i++) { const n = (i + 1) % 4; M.push([C(t1, i), C(t1, n), r * 0.8]);                        // rings
            M.push([C(t0, i), C(t1, n), r * 0.6]); M.push([C(t0, n), C(t1, i), r * 0.6]); }                                  // X bracing
        }
        const g = new THREE.Group(), m = mat(Object.assign({ mat: 'iron' in MATS ? 'iron' : 'darksteel' }, o));
        g.add(new THREE.Mesh(members(M), m));
        (o.decks || []).forEach(t => { const s = half(t) * 2 + r * 6, d = new THREE.Mesh(new THREE.BoxGeometry(s, h * 0.012 + r * 2, s), m); d.position.y = Y(t); g.add(d); });
        if (o.spire !== false) { const sp = new THREE.Mesh(new THREE.CylinderGeometry(r * 0.4, r * 1.2, h * 0.08, 12), m); sp.position.y = h * 1.04; g.add(sp); }
        return place(g, Object.assign({ edges: false }, o));
      },
      // WHEEL: tyre + rim + hub + spokes, axle along z (rolls along x). {r, w, spokes, rim:'aluminium', tyre:'rubber', style:'car'|'bike'}
      // Works with copies/mirror for a set of wheels; s.spin(wheels, 2, 'z') turns each on its own axle.
      wheel(o = {}) {
        return arrayed(o, oo => {
          const R = oo.r || 0.4, bike = oo.style === 'bike', t = bike ? R * 0.06 : (oo.w || R * 0.5) / 2, g = new THREE.Group();
          const tyre = new THREE.Mesh(new THREE.TorusGeometry(R - t, t, 20, 64), mat({ mat: oo.tyre || 'rubber' })); g.add(tyre);
          const rimM = mat({ mat: oo.rim || (bike ? 'steel' : 'aluminium') }), rr = R - 2 * t;
          const rim = new THREE.Mesh(new THREE.CylinderGeometry(rr, rr, bike ? t * 1.2 : t * 1.6, 48, 1, true), rimM); rim.rotation.x = Math.PI / 2; g.add(rim);
          const hub = new THREE.Mesh(new THREE.CylinderGeometry(R * 0.12, R * 0.12, bike ? t * 3 : t * 2, 24), rimM); hub.rotation.x = Math.PI / 2; g.add(hub);
          const n = oo.spokes ?? (bike ? 28 : 5), M = [];
          for (let i = 0; i < n; i++) { const a = i / n * Math.PI * 2; M.push([[Math.cos(a) * R * 0.12, Math.sin(a) * R * 0.12, 0], [Math.cos(a) * rr, Math.sin(a) * rr, 0], bike ? R * 0.006 : R * 0.07]); }
          if (n) g.add(new THREE.Mesh(members(M), rimM));
          return place(g, Object.assign({ edges: false }, oo));
        });
      },
      // GROUND: a flat surface under the model. kind:'grass'|'pitch'|'road'|'water'|'sand'|'floor'|'tarmac', {w, d, at}
      ground(o = {}) {
        const c = document.createElement('canvas'); c.width = 1024; c.height = Math.round(1024 * (o.d || 6) / (o.w || 6)); const g = c.getContext('2d'), W = c.width, Hh = c.height;
        const kind = o.kind || 'grass', line = (x1, y1, x2, y2) => { g.beginPath(); g.moveTo(x1, y1); g.lineTo(x2, y2); g.stroke(); };
        const fills = { grass: '#5f9e4f', pitch: '#4f9a45', road: '#4a4d52', tarmac: '#55585d', water: '#3d7fb5', sand: '#e3cf9b', floor: '#d9d2c4' };
        g.fillStyle = fills[kind] || fills.grass; g.fillRect(0, 0, W, Hh);
        if (kind === 'grass' || kind === 'pitch') { g.fillStyle = 'rgba(255,255,255,0.06)'; for (let i = 0; i < 12; i += 2) g.fillRect(i * W / 12, 0, W / 12, Hh); }
        if (kind === 'pitch') { const m = W * 0.05; g.strokeStyle = 'rgba(255,255,255,0.9)'; g.lineWidth = W * 0.006; g.strokeRect(m, m, W - 2 * m, Hh - 2 * m);
          line(W / 2, m, W / 2, Hh - m); g.beginPath(); g.arc(W / 2, Hh / 2, Hh * 0.15, 0, Math.PI * 2); g.stroke();
          [m, W - m - W * 0.16].forEach(x => g.strokeRect(x, Hh * 0.22, W * 0.16, Hh * 0.56)); [m, W - m - W * 0.06].forEach(x => g.strokeRect(x, Hh * 0.37, W * 0.06, Hh * 0.26)); }
        if (kind === 'road') { g.strokeStyle = '#f2f2f2'; g.lineWidth = Hh * 0.02; line(0, Hh * 0.06, W, Hh * 0.06); line(0, Hh * 0.94, W, Hh * 0.94);
          g.strokeStyle = '#f5c542'; g.setLineDash([W * 0.05, W * 0.04]); line(0, Hh / 2, W, Hh / 2); g.setLineDash([]); }
        if (kind === 'water') { g.strokeStyle = 'rgba(255,255,255,0.25)'; g.lineWidth = 3; for (let i = 0; i < 40; i++) { const x = (i * 97) % W, y = (i * 61) % Hh; line(x, y, x + 40, y); } }
        const tex = new THREE.CanvasTexture(c); tex.colorSpace = THREE.SRGBColorSpace; tex.anisotropy = 8;
        const m = new THREE.Mesh(new THREE.PlaneGeometry(o.w || 6, o.d || 6), new THREE.MeshStandardMaterial({ map: tex, roughness: kind === 'water' ? 0.15 : 0.9, metalness: 0 }));
        m.rotation.x = -Math.PI / 2; const at = o.at || [0, 0, 0]; m.position.set(at[0], at[1], at[2]); m.receiveShadow = true;
        world.add(m); if (o.hidden) m.visible = false; refitSoon(); return m;
      },
      // FILL: many small copies drawn at once (stadium seats, a crowd, trees in a park, windows, bricks).
      // kind:'seat'|'person'|'tree'|'box'|'dot', where: rings:[{r, y, count}] | grid:{w, d, nx, nz, y} | points:[[x,y,z]...], colors:[...], size
      fill(o = {}) {
        const sz = o.size || 0.06, kind = o.kind || 'box', P = [];
        (o.rings || []).forEach(q => { for (let i = 0; i < (q.count || 60); i++) { const a = i / (q.count || 60) * Math.PI * 2; P.push([Math.cos(a) * (q.rx ?? q.r), q.y || 0, Math.sin(a) * (q.rz ?? q.r), -a]); } });
        if (o.grid) { const q = o.grid; for (let i = 0; i < (q.nx || 10); i++) for (let j = 0; j < (q.nz || 10); j++) P.push([-q.w / 2 + (i + 0.5) * q.w / q.nx, q.y || 0, -q.d / 2 + (j + 0.5) * q.d / q.nz, 0]); }
        (o.points || []).forEach(p => P.push([p[0], p[1], p[2], 0]));
        const geo = kind === 'seat' ? new THREE.BoxGeometry(sz, sz * 0.8, sz)
                  : kind === 'person' ? new THREE.CapsuleGeometry(sz * 0.35, sz * 0.9, 4, 8)
                  : kind === 'tree' ? new THREE.ConeGeometry(sz * 0.5, sz * 1.6, 8)
                  : kind === 'dot' ? new THREE.SphereGeometry(sz * 0.5, 8, 6) : new THREE.BoxGeometry(sz, sz, sz);
        const inst = new THREE.InstancedMesh(geo, new THREE.MeshStandardMaterial({ roughness: 0.7 }), Math.min(20000, P.length));
        const cols = (o.colors || [o.color || 'blue']).map(c => new THREE.Color(col(c))), d = new THREE.Object3D();
        P.slice(0, 20000).forEach((p, i) => { d.position.set(p[0], p[1] + (kind === 'person' ? sz * 0.8 : sz * 0.4), p[2]); d.rotation.set(0, p[3], 0); d.updateMatrix();
          inst.setMatrixAt(i, d.matrix); inst.setColorAt(i, cols[(i * 7 + (i >> 3)) % cols.length]); });
        inst.castShadow = inst.receiveShadow = true; (o.parent || world).add(inst); if (o.hidden) inst.visible = false; refitSoon(); return inst;
      },
      // CABLE: a hanging cable between two points with a sag (suspension bridges, power lines, ziplines, washing lines).
      // {from, to, sag (how far the middle drops), r, mat, drops:{count, toY, r}}: hangers whose tops sit ON the curve and
      // whose bottoms reach toY (the deck). The maths is done here, so hangers always touch the cable.
      cable(o = {}) {
        const A = o.from || [-2, 2, 0], B = o.to || [2, 2, 0], sag = o.sag ?? 0.5, n = 64;
        const C = [(A[0] + B[0]) / 2, (A[1] + B[1]) / 2, (A[2] + B[2]) / 2];      // built around its middle, so mirror/copies work
        const at = t => [A[0] + (B[0] - A[0]) * t - C[0], A[1] + (B[1] - A[1]) * t - sag * 4 * t * (1 - t) - C[1], A[2] + (B[2] - A[2]) * t - C[2]];
        const g = new THREE.Group(), m = mat(Object.assign({ mat: 'steel' }, o));
        const curve = new THREE.CatmullRomCurve3(Array.from({ length: n + 1 }, (_, i) => new THREE.Vector3(...at(i / n))));
        g.add(new THREE.Mesh(new THREE.TubeGeometry(curve, 200, o.r ?? 0.03, 10), m));
        if (o.drops) { const d = o.drops, c = d.count || 12, M = [];
          for (let i = 1; i <= c; i++) { const t = i / (c + 1), top = at(t); if (top[1] + C[1] > (d.toY ?? 0)) M.push([top, [top[0], (d.toY ?? 0) - C[1], top[2]], d.r ?? (o.r ?? 0.03) * 0.35]); }
          if (M.length) g.add(new THREE.Mesh(members(M), m)); }
        g.userData.at = at;                 // s.cable(...).userData.at(t) gives a point on the cable
        return arrayed(o, oo => { const gg = g.clone(); return place(gg, Object.assign({ edges: false }, oo, { from: undefined, to: undefined, at: [C[0] + (oo.at ? oo.at[0] : 0), C[1] + (oo.at ? oo.at[1] : 0), C[2] + (oo.at ? oo.at[2] : 0)] })); });
      },
      move(m, o = {}) { movers.push({ m, o, home: m.position.clone(), base: m.scale.clone(), t0: performance.now() }); return m; },
      // {each:true} spins every item of an array on its own centre (drone props, wheels); {each:false} turns the whole set
      spin(m, speed = 1, axis = 'y', o = {}) { if (o.each !== undefined) m.userData.spinEach = !!o.each; spinners.push({ mesh: m, speed, axis }); },
      // ---------- reveals ----------
      // pop parts in (springy scale), turn on flows, fade in labels; arrows grow along their length
      show(...objs) {
        objs.flat().forEach(o => {
          if (!o) return;
          if (o.dots) { o.on = true; o.dots.forEach(d => d.visible = true); return; }
          if (o.show && o.el) { o.show(); return; }
          if (o.userData && o.userData.ghost) unghost(o, false);
          if (o.visible && !o.userData.hiddenOnce) return;
          o.visible = true; o.userData.hiddenOnce = false;
          const base = o.userData.base || o.scale.clone();
          anims.push({ t0: performance.now(), dur: o.userData.grow ? 650 : 480, f: t => {
            const k = o.userData.grow ? easeIO(t) : backOut(t);
            o.scale.set(base.x * Math.max(0.001, k), base.y * Math.max(0.001, k), base.z * Math.max(0.001, k));
          } });
        });
      },
      hide(...objs) { objs.flat().forEach(o => { if (o.dots) { o.on = false; o.dots.forEach(d => d.visible = false); } else if (o.el) o.hideL(); else o.visible = false; }); },
      // cut a part open so the inside shows: a plane slices it (axis 'x'|'y'|'z', keep 'pos'|'neg'), animated
      cut(m, o = {}) {
        const n = new THREE.Vector3(o.axis === 'x' ? 1 : 0, o.axis === 'y' ? 1 : 0, (o.axis || 'z') === 'z' ? 1 : 0).multiplyScalar(o.keep === 'pos' ? 1 : -1);
        const ax = new THREE.Vector3(Math.abs(n.x), Math.abs(n.y), Math.abs(n.z));
        const plane = new THREE.Plane(), C = { m, n, ax, at: o.at ?? 0, plane, from: o.instant ? (o.at ?? 0) : (o.keep === 'pos' ? -1 : 1) * fitR * 1.6, t0: performance.now(), dur: (o.dur ?? 1.1) * 1000 };
        m.traverse(c => { if (c.material && !c.userData.isCap) { const fix = q => { q = q.clone(); q.clippingPlanes = [plane]; if (!c.userData.isHull) q.side = THREE.DoubleSide; q.clipShadows = true; return q; }; c.material = Array.isArray(c.material) ? c.material.map(fix) : fix(c.material); } });
        // solid cut faces: a closed part's inside drawn flat in a deeper tone of its colour reads as a solid section.
        // Open shells (a lathe casing, an open cylinder) stay hollow. o.cap:false turns caps off, o.cap:true forces them.
        if (o.cap !== false) {
          const solid = [];
          m.traverse(c => { if (c.isMesh && !c.userData.isHull && !c.userData.isCap && !c.material.transparent && (o.cap === true || isClosed(c.geometry))) solid.push(c); });
          solid.forEach(c => {
            c.material.side = THREE.FrontSide;           // else the part's own inner faces fight the cap and the cut looks hollow
            const capC = (c.userData.capColor !== undefined ? new THREE.Color(c.userData.capColor) : c.material.color ? c.material.color.clone() : new THREE.Color(0x9a9a9a)).multiplyScalar(o.capShade ?? 0.62);
            const cap = new THREE.Mesh(c.geometry, new THREE.MeshBasicMaterial({ color: capC, side: THREE.BackSide, clippingPlanes: [plane] }));
            cap.userData.isCap = true; cap.raycast = () => {}; c.add(cap);
          });
        }
        cuts.push(C); return C;
      },
      // pull parts apart along their direction from the centre (or o.dir), and back with explode(parts, 0)
      explode(list, amount = 1, o = {}) {
        const c = o.center ? new THREE.Vector3(...o.center) : new THREE.Box3().setFromObject(world).getCenter(new THREE.Vector3());
        list.forEach((p, i) => {
          const home = p.userData.home, dir = o.dir ? new THREE.Vector3(...o.dir).multiplyScalar(i - (list.length - 1) / 2) : home.clone().sub(c);
          if (dir.lengthSq() < 1e-6) dir.set(0, 1, 0).multiplyScalar(i - (list.length - 1) / 2);
          const from = p.position.clone(), to = home.clone().addScaledVector(o.dir ? dir : dir.normalize(), amount * (o.dist ?? fitR * 0.35));
          anims.push({ t0: performance.now() + i * 60, dur: (o.dur ?? 0.9) * 1000, f: t => p.position.lerpVectors(from, to, easeIO(t)) });
        });
      },
      // camera: s.view('side'|'front'|'top'|'3/4'|'low'|'back'|[x,y,z], {zoom, dur}); s.focus(part, {zoom:1.8})
      view(v, o = {}) { moveCam(v, o); },
      focus(p, o = {}) {
        const at = (p.isObject3D ? new THREE.Box3().setFromObject(p).getCenter(new THREE.Vector3()) : new THREE.Vector3(...p));
        moveCam(o.view || camDir.toArray(), { zoom: o.zoom || 1.8, dur: o.dur, at });
      },
      // pastel chip label on a leader line to a part (or [x,y,z]); side: auto|left|right|top|bottom
      label(target, text, o = {}) {
        const c = CHIP[o.color] || CHIP[CHIP_ORDER[labels.length % CHIP_ORDER.length]];
        const el = document.createElement('div');
        el.textContent = text; el.dataset.part = text;
        Object.assign(el.style, {
          position: 'absolute', font: '16px/1.2 Hand, system-ui', color: '#1E1E1E', whiteSpace: 'nowrap',
          padding: '3px 9px 2px', borderRadius: '5px', background: c[0], border: `1.2px solid ${c[1]}`,
          boxShadow: '0 1px 2px rgba(0,0,0,.12)', opacity: 0, transform: 'scale(.85)', transition: 'opacity .3s, transform .35s cubic-bezier(.34,1.56,.64,1)'
        });
        ov.appendChild(el);
        const line = document.createElementNS('http://www.w3.org/2000/svg', 'path');
        Object.assign(line.style, { opacity: 0, transition: 'opacity .3s' });
        line.setAttribute('fill', 'none'); line.setAttribute('stroke', o.dark ? '#fff' : ink); line.setAttribute('stroke-width', '1.4');
        const dot = document.createElementNS('http://www.w3.org/2000/svg', 'circle');
        dot.setAttribute('r', '3.4'); dot.setAttribute('fill', '#fff'); dot.setAttribute('stroke', ink); dot.setAttribute('stroke-width', '1.6');
        Object.assign(dot.style, { opacity: 0, transition: 'opacity .3s' });
        const halo = line.cloneNode(); halo.style.opacity = 0; halo.style.transition = 'opacity .3s'; halo.setAttribute('stroke', isLight(ink) ? 'rgba(0,0,0,.55)' : 'rgba(255,255,255,.8)'); halo.setAttribute('stroke-width', '4');
        svg.appendChild(halo); svg.appendChild(line); svg.appendChild(dot);
        if (target.isObject3D && !target.userData.part) { target.userData.part = text; parts.push(target); }
        const L = { target, el, line, halo, dot, side: o.side || 'auto', dist: o.dist || 64, at: o.at, on: false };
        L.show = () => { L.on = true; el.style.opacity = 1; el.style.transform = 'scale(1)'; line.style.opacity = .9; halo.style.opacity = .9; dot.style.opacity = 1; };
        L.hideL = () => { L.on = false; el.style.opacity = 0; line.style.opacity = 0; halo.style.opacity = 0; dot.style.opacity = 0; };
        if (!o.hidden) setTimeout(L.show, 60);
        labels.push(L); return L;
      },
      // gentle back-and-forth turn so it reads as 3D (degrees); 0 = still
      sway: opts.sway ?? 14,
      fit,
      parts
    };

    function roundBox(w, h, d, r) {
      const s = new THREE.Shape(), x = -w / 2, y = -h / 2;
      s.moveTo(x + r, y); s.lineTo(x + w - r, y); s.quadraticCurveTo(x + w, y, x + w, y + r); s.lineTo(x + w, y + h - r);
      s.quadraticCurveTo(x + w, y + h, x + w - r, y + h); s.lineTo(x + r, y + h); s.quadraticCurveTo(x, y + h, x, y + h - r);
      s.lineTo(x, y + r); s.quadraticCurveTo(x, y, x + r, y);
      const g = new THREE.ExtrudeGeometry(s, { depth: d - 2 * Math.min(r, d / 3), bevelEnabled: true, bevelSize: Math.min(r, d / 3), bevelThickness: Math.min(r, d / 3), bevelSegments: 4 });
      g.translate(0, 0, -(d - 2 * Math.min(r, d / 3)) / 2); return g;
    }

    const tmp = new THREE.Vector3();
    function anchor(L) {
      if (Array.isArray(L.target)) { tmp.set(...L.target); tmp.applyMatrix4(world.matrixWorld); return tmp; }
      L.target.updateWorldMatrix(true, false);
      if (L.at) { tmp.set(...L.at); return tmp.applyMatrix4(L.target.matrixWorld); }
      // found from where the camera is now; found again once the camera has really moved (the entrance swing,
      // a view change), so a point seen from the old angle never ends up hidden behind another part
      const nowT = performance.now();
      if (!L.autoAt || (L.autoCam && L.autoCam.distanceTo(cam.position) > fitR * 0.08 && nowT - (L.autoT || 0) > 400)) {
        if (L.target.userData) L.target.userData.anchorHidden = false;
        L.autoAt = surfaceAnchor(L.target); L.autoCam = cam.position.clone(); L.autoT = nowT;
        if (L.dashed && !(L.target.userData && L.target.userData.anchorHidden)) { L.dashed = false; L.line.removeAttribute('stroke-dasharray'); L.halo.removeAttribute('stroke-dasharray'); }
      }
      if (L.autoAt) { tmp.copy(L.autoAt); return tmp.applyMatrix4(L.target.matrixWorld); }
      return new THREE.Box3().setFromObject(L.target).getCenter(tmp);
    }
    // A leader should touch the part itself, not the empty middle of a ring, bowl or group of towers:
    // aim through the centre and keep the hit if it lands on this part; otherwise take the part's own vertex
    // nearest the centre that the camera can actually see. Found once, kept in the part's local space.
    const aimRay = new THREE.Raycaster();
    function surfaceAnchor(obj) {
      try {
        const box = new THREE.Box3().setFromObject(obj); if (box.isEmpty()) return null;
        const c = box.getCenter(new THREE.Vector3()), camPos = cam.position.clone();
        const owns = o => { while (o) { if (o === obj) return true; o = o.parent; } return false; };
        const solids = parts.filter(q => q.visible);
        aimRay.set(camPos, c.clone().sub(camPos).normalize());
        const first = aimRay.intersectObjects(solids, true).find(h => !h.object.userData.isHull);
        const inv = obj.matrixWorld.clone().invert();
        // a part of one melted organic surface: aim at the surface right over this part's own skeleton
        if (obj.userData.skel && obj.userData.skel.length) {
          const sk = obj.userData.skel.map(q => ({ p: q.p.clone().applyMatrix4(obj.matrixWorld), R: q.R }));
          const mid = sk.reduce((m, q) => m.add(q.p), new THREE.Vector3()).multiplyScalar(1 / sk.length);
          sk.sort((u, v) => u.p.distanceTo(mid) - v.p.distanceTo(mid));
          for (const q of sk) {
            aimRay.set(camPos, q.p.clone().sub(camPos).normalize());
            const h = aimRay.intersectObjects(solids.concat(obj.userData.surface ? [obj.userData.surface] : []), true).find(x => !x.object.userData.isHull && !x.object.userData.isCap);
            if (h && h.point.distanceTo(q.p) < q.R * 1.6) return h.point.clone().applyMatrix4(inv);
          }
          return sk[0].p.clone().applyMatrix4(inv);       // hidden behind something: its own centre, still on the right part
        }
        if (first && owns(first.object)) return first.point.clone().applyMatrix4(inv);
        const cands = [];
        obj.traverse(m => {
          if (!m.isMesh || !m.geometry || !m.geometry.attributes.position || m.userData.isHull) return;
          const pos = m.geometry.attributes.position, step = Math.max(1, Math.floor(pos.count / 160));
          for (let i = 0; i < pos.count; i += step) cands.push(new THREE.Vector3().fromBufferAttribute(pos, i).applyMatrix4(m.matrixWorld));
        });
        cands.sort((u, v) => u.distanceTo(c) - v.distanceTo(c));
        // the part's own point nearest its centre that the camera can see (up to 240 tries, nearest first)
        for (const v of cands.slice(0, 240)) {
          const dir = v.clone().sub(camPos), len = dir.length();
          aimRay.set(camPos, dir.normalize()); aimRay.far = len + 1e-3;
          const h = aimRay.intersectObjects(solids, true).find(x => !x.object.userData.isHull);
          aimRay.far = Infinity;
          if (!h || owns(h.object) || h.distance > len - fitR * 0.01) return v.applyMatrix4(inv);   // another part in front, however close, blocks it
        }
        // fully hidden behind another part: point at its top (where it is, not at whatever hides it), leader drawn dashed
        if (!cands.length) return null;
        obj.userData.anchorHidden = true;
        const top = cands.reduce((m, v) => (v.y > m.y + 1e-4 || (Math.abs(v.y - m.y) <= 1e-4 && v.distanceTo(c) < m.distanceTo(c))) ? v : m, cands[0]);
        return top.applyMatrix4(inv);
      } catch (e) { return null; }
    }
    function project(v) { const p = v.clone().project(cam); return [(p.x + 1) / 2 * W, (1 - p.y) / 2 * H]; }

    // clickable parts: chips + each named 3D part's on-screen box, for Notch's click-to-explore
    window.__extraParts = () => parts.filter(p => p.visible).map(p => {
      const b = new THREE.Box3().setFromObject(p); if (b.isEmpty()) return null;
      let x0 = 1e9, y0 = 1e9, x1 = -1e9, y1 = -1e9;
      for (let i = 0; i < 8; i++) {
        const v = new THREE.Vector3(i & 1 ? b.max.x : b.min.x, i & 2 ? b.max.y : b.min.y, i & 4 ? b.max.z : b.min.z);
        const [x, y] = project(v); x0 = Math.min(x0, x); y0 = Math.min(y0, y); x1 = Math.max(x1, x); y1 = Math.max(y1, y);
      }
      const hr = host.getBoundingClientRect();
      return { label: p.userData.part, x: hr.left + x0, y: hr.top + y0, w: x1 - x0, h: y1 - y0 };
    }).filter(Boolean).sort((a, b) => b.w * b.h - a.w * a.h);   // big first, so small parts on top win the click
    setInterval(() => { try { Kit.reportParts(); } catch (e) {} }, 1500);

    let started = false, t0 = 0, enterUntil = 0;
    // ---- idle throttle: the card stops drawing when nothing moves (like a printed page), and wakes on any change ----
    let lastWake = performance.now(), sleeping = false, lastRender = 0, swayAmp = 0;
    const HOLD = opts.idleAfter ?? 14000;                // sway this long after the last change, then settle and rest
    let loopActive = false;
    if (window.Kit && Kit.loop && !Kit.loop.__k3d) { const L0 = Kit.loop; Kit.loop = function () { loopActive = true; return L0.apply(this, arguments); }; Kit.loop.__k3d = true; }
    function wake() { lastWake = performance.now(); if (sleeping) { sleeping = false; requestAnimationFrame(frame); } }
    host.addEventListener('pointermove', wake); host.addEventListener('pointerdown', wake);
    document.addEventListener('visibilitychange', () => { if (!document.hidden) wake(); });
    function start(now) {
      started = true; t0 = now; fit(); worldBox = new THREE.Box3().setFromObject(world);
      camDir = new THREE.Vector3(...(VIEWS[opts.view || '3/4'] || VIEWS['3/4'])).normalize();
      const enter = camDir.clone().applyAxisAngle(new THREE.Vector3(0, 1, 0), opts.enter ?? 0.6);
      if (!Number.isFinite(dist) || dist <= 0) dist = 10;
      const d0 = fitDist(camDir, look, opts.zoom || 1); if (fitAt && Number.isFinite(fitAt.x)) look.copy(fitAt);
      setCam(enter, d0 * 1.18, look);
      camFrom = { dir: enter, d: d0 * 1.18, at: look.clone() }; camTo = { dir: camDir.clone(), d: d0, at: look.clone() };
      camT0 = now; camDur = 1400; enterUntil = now + 1400;
    }
    function frame(now) {
      if (!started) start(now);
      if (document.hidden) { sleeping = true; return; }
      const cutting = cuts.some(C => now < C.t0 + C.dur), streaming = typeof ghosts !== 'undefined' && ghosts.size > 0;
      const busy = !!camTo || anims.length > 0 || cutting || streaming || now < enterUntil + 500;
      const ambient = spinners.length > 0 || flows.some(f => f.on) || loopActive || movers.length > 0;
      const quiet = now - lastWake > HOLD;
      // sway eases in after a wake and out once quiet, so it never jumps
      const dt = Math.min(0.1, (now - (frame.prev || now)) / 1000); frame.prev = now;
      swayAmp += ((quiet ? 0 : 1) - swayAmp) * (1 - Math.exp(-dt / (quiet ? 0.9 : 0.7)));   // time-based ease
      if (!busy && !ambient && quiet && swayAmp < 0.004) { sleeping = true; renderer.render(sc, cam); return; }
      if (!busy && (ambient || quiet) && now - lastRender < 31) { requestAnimationFrame(frame); return; }   // ~30 fps
      lastRender = now;
      api.__renders = (api.__renders || 0) + 1;
      const t = (now - t0) / 1000;
      if (camTo) {
        const k = easeIO(Math.min(1, (now - camT0) / camDur));
        const dir = camFrom.dir.clone().lerp(camTo.dir, k).normalize();
        look.lerpVectors(camFrom.at, camTo.at, k);
        setCam(dir, THREE.MathUtils.lerp(camFrom.d, camTo.d, k), look);
        if (k >= 1) { camDir.copy(camTo.dir); camTo = null; }
      }
      const swayT = Math.max(0, (now - enterUntil) / 1000);
      world.rotation.y = (api.sway * Math.PI / 180) * Math.sin(swayT * 0.3) * Math.min(1, swayT / 2) * swayAmp + (opts.turn ?? 0);
      // spin about the part's OWN axle (local axis), never by adding to one Euler angle: once a rotor is turned to lie
      // along an engine or a car, rotation[axis] += … makes it tumble end over end instead of turning in place.
      spinners.forEach(s => { const ax = new THREE.Vector3(s.axis === 'x' ? 1 : 0, s.axis === 'y' ? 1 : 0, s.axis === 'z' ? 1 : 0);
                              if (s.mesh.userData.spinEach) s.mesh.children.forEach(c => { if (c.isMesh || c.isGroup) c.rotateOnAxis(ax, 0.02 * s.speed); });
                              else s.mesh.rotateOnAxis(ax, 0.02 * s.speed); });
      movers.forEach(v => {
        const tt = (now - v.t0) / 1000, o = v.o;
        if (o.bob) { const b = o.bob, ax = b.axis || 'y'; v.m.position[ax] = v.home[ax] + (b.amount ?? 0.1) * Math.sin(tt / (b.period || 3) * Math.PI * 2); }
        if (o.pulse) { const k = 1 + (o.pulse.amount ?? 0.08) * Math.sin(tt / (o.pulse.period || 1) * Math.PI * 2); v.m.scale.copy(v.base).multiplyScalar(k); }
        if (o.orbit) { const b = o.orbit, c = new THREE.Vector3(...(b.center || [0, 0, 0])), axis = b.axis === 'x' ? new THREE.Vector3(1, 0, 0) : b.axis === 'z' ? new THREE.Vector3(0, 0, 1) : new THREE.Vector3(0, 1, 0);
          v.m.position.copy(v.home).sub(c).applyAxisAngle(axis, tt / (b.period || 8) * Math.PI * 2).add(c); }
        if (o.path && o.path.points && o.path.points.length > 1) { v.curve ||= new THREE.CatmullRomCurve3(o.path.points.map(p => new THREE.Vector3(...p)), !!o.path.closed);
          let u = tt / (o.path.period || 6); u = o.path.once ? Math.min(1, u) : u % 1; v.m.position.copy(v.curve.getPointAt(u)); }
      });
      for (let i = anims.length - 1; i >= 0; i--) {
        const a = anims[i], k = (now - a.t0) / a.dur; if (k < 0) continue;
        a.f(Math.min(1, k)); if (k >= 1) anims.splice(i, 1);
      }
      world.updateMatrixWorld(true);
      cuts.forEach(C => {
        const k = easeIO(Math.min(1, (now - C.t0) / C.dur)), at = THREE.MathUtils.lerp(C.from, C.at, k);
        C.plane.setFromNormalAndCoplanarPoint(C.n, C.ax.clone().multiplyScalar(at));
        C.plane.applyMatrix4(world.matrixWorld);
      });
      flows.forEach(f => { if (!f.on) return; f.dots.forEach((d, i) => d.position.copy(f.curve.getPointAt((t * f.speed + i / f.dots.length) % 1))); });
      renderer.render(sc, cam);
      // the step caption at the bottom of the card is text too: labels stay above it, never on it
      const floor = captionFloor();
      const placed = [], cx = W / 2;
      // every anchor dot is an obstacle: a label never sits on top of the part another label points at
      const dots = labels.filter(L => L.on).map(L => project(anchor(L)));
      const done = [];
      labels.forEach(L => {
        if (!L.on) return;
        const [px, py] = project(anchor(L));
        const w = L.el.offsetWidth, h = L.el.offsetHeight;
        // try spots in order (last good spot first, so labels don't jump), keep the first one that collides with nothing
        const pref = L.side === 'auto' ? (px < cx ? 'left' : 'right') : L.side;
        const opp = { left: 'right', right: 'left', top: 'bottom', bottom: 'top' }[pref];
        const spot = (sd, k) => {
          const dd = L.dist * k; let x = px, y = py - h / 2;
          if (sd === 'right') x = px + dd; if (sd === 'left') x = px - dd - w;
          if (sd === 'top') { y = py - dd - h; x = px - w / 2; } if (sd === 'bottom') { y = py + dd; x = px - w / 2; }
          return [Math.max(6, Math.min(W - w - 6, x)), Math.max(44, Math.min(floor - h - 6, y))];
        };
        const hits = (x, y) => placed.some(P => x < P.x + P.w + 8 && x + w + 8 > P.x && y < P.y + P.h + 6 && y + h + 6 > P.y)
          || dots.some(([dx, dy]) => dx > x - 10 && dx < x + w + 10 && dy > y - 8 && dy < y + h + 8);
        const tries = [];
        if (L.last) tries.push(L.last);
        [1, 1.7, 2.4].forEach(k => [pref, opp, 'top', 'bottom'].forEach(sd => tries.push([sd, k])));
        let side = pref, lx, ly, ok = false;
        for (const [sd, k] of tries) { [lx, ly] = spot(sd, k); if (!hits(lx, ly)) { side = sd; L.last = [sd, k]; ok = true; break; } }
        if (!ok) {                                              // crowded everywhere: stack below the nearest neighbour
          [lx, ly] = spot(pref, 1); side = pref;
          for (let pass = 0; pass < 4; pass++) for (const P of placed)
            if (lx < P.x + P.w + 8 && lx + w + 8 > P.x && ly < P.y + P.h + 6 && ly + h + 6 > P.y) ly = (ly >= P.y ? P.y + P.h + 6 : P.y - h - 6);
          ly = Math.max(44, Math.min(floor - h - 6, ly));
        }
        placed.push({ x: lx, y: ly, w, h });
        done.push({ L, px, py, lx, ly, w, h, side });
      });
      // two leaders crossing read as a tangle: swap the two labels' spots when that uncrosses them (same-side pairs only)
      const end = d => [d.side === 'right' ? d.lx : d.side === 'left' ? d.lx + d.w : d.lx + d.w / 2,
                        d.side === 'top' ? d.ly + d.h : d.side === 'bottom' ? d.ly : d.ly + d.h / 2];
      const cross = (a, b, c, d) => { const o = (p, q, r) => Math.sign((q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]));
        return o(a, b, c) !== o(a, b, d) && o(c, d, a) !== o(c, d, b); };
      for (let i = 0; i < done.length; i++) for (let j = i + 1; j < done.length; j++) {
        const A = done[i], B = done[j];
        if (A.side !== B.side || !cross([A.px, A.py], end(A), [B.px, B.py], end(B))) continue;
        // swap the label boxes' anchoring corners: keep each box's own size, trade the vertical slots
        const ay = A.ly + A.h / 2, by2 = B.ly + B.h / 2;
        A.ly = by2 - A.h / 2; B.ly = ay - B.h / 2;
        if (A.side === 'left') { const ar = A.lx + A.w, br = B.lx + B.w; A.lx = br - A.w; B.lx = ar - B.w; }
        else if (A.side === 'right') { const t = A.lx; A.lx = B.lx; B.lx = t; }
        else { const ac = A.lx + A.w / 2, bc = B.lx + B.w / 2; A.lx = bc - A.w / 2; B.lx = ac - B.w / 2; }
        A.L.last = null; B.L.last = null;
      }
      done.forEach(d => {
        const { L, px, py, lx, ly, w, h, side } = d;
        L.el.style.left = lx + 'px'; L.el.style.top = ly + 'px';
        const ex = side === 'right' ? lx : side === 'left' ? lx + w : lx + w / 2;
        const ey = side === 'top' ? ly + h : side === 'bottom' ? ly : ly + h / 2;
        const bx = (px + ex) / 2 + (ey - py) * 0.1, by = (py + ey) / 2 - (ex - px) * 0.1;
        L.line.setAttribute('d', `M${px.toFixed(1)},${py.toFixed(1)} Q${bx.toFixed(1)},${by.toFixed(1)} ${ex.toFixed(1)},${ey.toFixed(1)}`); L.halo.setAttribute('d', L.line.getAttribute('d'));
        if (!Array.isArray(L.target) && L.target.userData && L.target.userData.anchorHidden && !L.dashed) { L.dashed = true; L.line.setAttribute('stroke-dasharray', '4 4'); L.halo.setAttribute('stroke-dasharray', '4 4'); }
        L.dot.setAttribute('cx', px); L.dot.setAttribute('cy', py);
      });
      requestAnimationFrame(frame);
    }
    requestAnimationFrame(frame);
    // any call into the scene (show, view, focus, cut, explode, label ...) wakes the card
    for (const k of Object.keys(api)) if (typeof api[k] === 'function' && k !== 'wake') { const f = api[k]; api[k] = function () { wake(); return f.apply(this, arguments); }; }
    api.wake = wake;
    // ---- turn it and explore it with the mouse (patch O). Swift calls these with card coordinates. ----
    const sway0 = api.sway, ray = new THREE.Raycaster(), ndc = new THREE.Vector2();
    let hot = null, tip = null;
    const local = (x, y) => { const r = host.getBoundingClientRect(); return [x - r.left, y - r.top]; };
    api.orbit = (dx, dy) => {                     // drag: yaw around the model, tilt within limits
      wake(); camTo = null; api.sway = 0;
      const d = cam.position.distanceTo(look), up = new THREE.Vector3(0, 1, 0);
      let dir = camDir.clone().applyAxisAngle(up, -dx * 0.009);
      const side = new THREE.Vector3().crossVectors(up, dir).normalize(), tilted = dir.clone().applyAxisAngle(side, -dy * 0.007);
      if (tilted.y > -0.2 && tilted.y < 0.97) dir = tilted;
      camDir.copy(dir.normalize()); setCam(camDir, d, look);
    };
    api.home = () => { api.sway = sway0; moveCam(opts.view || '3/4', { dur: 0.8 }); };   // double-click
    function glow(o, on) {
      o.traverse(c => { if (!c.isMesh || !c.material || c.userData.isHull || c.userData.isCap || !c.material.emissive) return;
        const m = c.material;
        if (on) { if (!c.userData.e0) c.userData.e0 = [m.emissive.getHex(), m.emissiveIntensity]; m.emissive.setHex(0x34d8a0); m.emissiveIntensity = 0.32; }
        else if (c.userData.e0) { m.emissive.setHex(c.userData.e0[0]); m.emissiveIntensity = c.userData.e0[1]; delete c.userData.e0; } });
    }
    api.hover = (x, y) => {                       // the part under the mouse lights up and shows its name
      let p = null;
      if (x >= 0) { const [lx, ly] = local(x, y); ndc.set(lx / W * 2 - 1, -(ly / H) * 2 + 1); ray.setFromCamera(ndc, cam);
        const hit = ray.intersectObjects(parts.filter(q => q.visible), true).find(h => !h.object.userData.isHull);
        p = hit ? hit.object : null; while (p && !p.userData.part) p = p.parent;
        if (!tip) { tip = document.createElement('div');
          Object.assign(tip.style, { position: 'absolute', pointerEvents: 'none', font: '600 12.5px -apple-system,system-ui', color: '#fff',
            background: 'rgba(18,20,24,.84)', padding: '4px 10px', borderRadius: '999px', transition: 'opacity .15s', opacity: 0, zIndex: 20, whiteSpace: 'nowrap' });
          host.appendChild(tip); }
        tip.style.left = (lx + 14) + 'px'; tip.style.top = (ly + 12) + 'px'; }
      if (p !== hot) { if (hot) glow(hot, false); hot = p; if (hot) glow(hot, true); wake(); }
      if (tip) { if (hot) tip.textContent = hot.userData.part; tip.style.opacity = hot ? 1 : 0; }
      return hot ? hot.userData.part : '';
    };
    window.__k3d = api;
    return api;
  }
  return { scene, PAL, MATS };
})();
