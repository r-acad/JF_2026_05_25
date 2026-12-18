(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.WingEngines = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';
  const KEY = 'engines.items';
  const defaults = { name: 'Engine 1', enabled: true, x: 0, y: 1, z: -1,
    mass: 1000, length: 3, aerodynamic_diameter: 0, E: 70e9, G: 26e9, A: 0.01, I1: 1e-4, I2: 1e-4, J: 2e-4,
    front_rib: 0, aft_rib: 0, aft_xc: 0.55, aft_patch_nodes: 1, aft_cap_length_m: 0, mount_model: 'rigid',
    mount_k_translation: 1e8, mount_k_rotation: 1e6, mount_mass_kg: 0,
    mount_force_allowable_N: 1e5, mount_moment_allowable_Nm: 2e4 };
  const mountPositive = ['mount_k_translation', 'mount_k_rotation', 'mount_force_allowable_N', 'mount_moment_allowable_Nm'];
  // Rib number 0 is automatic: Boxer attaches to the interior rib in line with the engine,
  // the one nearest the engine's BASIC Y (the engine axis lies along BASIC X).
  const AUTOMATIC = 0;
  const HELP = [
    'The engine is a flexible beam aligned with BASIC X, the line-of-flight direction, with two CBAR elements meeting at the centre of gravity. Its midpoint and centre of gravity share the entered BASIC X, Y and Z coordinates in metres. The endpoints are X minus half the length and X plus half the length. These coordinates are independent of the wing planform; they do not move automatically when the wing changes. A newly added engine starts with example values; replace its location, mass, length and stiffness data with the actual installation data.',
    'Aerodynamic diameter in metres sets the distance between opposite vertices of an open octagonal tube. Zero omits the tube. Each of the eight faces spans the engine length and uses the VLM chordwise subdivision. The wing and engines share the same flow solution. The tube applies its resultant force and moment at the engine CG. Thrust is a separate load. The tube does not simulate intake flow, jets or viscous drag.',
    'The engine mass is concentrated once at the centre of gravity. The two elastic beam elements are massless. The CG inertia uses a uniform slender-line estimate: Iyy = Izz = mass times length squared / 12 and Ixx = 0. This inertia estimate does not distribute the mass over the beam elements and does not represent axial spin inertia. Engine mass is independent of the elastic beam area and material density.',
    'Young\'s modulus E and shear modulus G are entered in GPa and saved in Pa. Area A is in square metres; bending inertias I1 and I2 and torsional constant J are in m to the fourth power. Both CBAR halves point along BASIC +X, with local Y along BASIC Y and local Z along BASIC Z. I1 is about Z (bending in XY); I2 is about Y (bending in XZ). These values define the finite axial, bending and torsional stiffnesses EA, EI1, EI2 and GJ. The defaults are examples. Both halves share these values. The forward beam end is free.',
    'The front RBE3 distributes the load from the midpoint / CG to the two upper front-spar-cap nodes at the physical ribs immediately inboard and outboard of the selected front rib. The aft RBE3 uses the corresponding two lower front-spar cap stations around the selected aft rib, plus a patch of one, three or five consecutive lower nodes on that rib. The patch includes the lower node nearest the requested x/c and shifts inwards at an edge. Its nodes share one unit of interpolation weight. Each neighboring cap station has one unit.',
    'Aft cap length sets the full length in metres along BASIC Y of each of the two lower cap pads. Zero uses a single node at each station. A positive length spreads each weight over a pad centred on its station. Each half must fit between the station and the next physical rib on that side. The preview includes both ends of each element that overlaps the pad, even if a node lies just beyond its edge. Refining the mesh changes the participating nodes while preserving the pad length.',
    'Rigid mounts connect the engine stations directly to the RBE3s. Elastic mounts add a CBUSH at each station. Each spring acts in all six BASIC directions with common stiffness for the three translations and common stiffness for the three rotations. Total mount mass is extra and split equally between the wing-side reference points. Force and moment limits apply to each mount. Replace the example stiffness and strength values with verified data.',
    'Aft x/c is measured from the leading edge as a fraction of the complete local aerodynamic chord. The point snaps to an existing lower-rib node. A target outside the structural box selects its nearest boundary node. Inspect the aft RBE3 to see requested and actual x/c. Refine the rib mesh if a closer point is needed. Each selected rib needs a physical rib on both sides. A positive aft cap length also requires a rib beyond each pad centre.',
    'RBE3 interpolation transfers forces and moments without making the wing patch rigid. Cap-node translations are used; a collinear or nearly collinear patch also uses the cap rotation needed to recover rotation about that line. This avoids a singular attachment without adding wing nodes elsewhere. No separate elastic pylon-shell structure is defined.',
    'An attachment rib left on Automatic, the setting of every new engine, is the rib in line with the engine: the interior physical rib nearest the engine\'s BASIC Y, the engine lying along the line of flight. It follows the engine when its Y position or the rib layout changes; after Create FEM the list names the rib in use. Select a numbered rib to attach elsewhere.',
    'Rib choices follow the numbered physical ribs in the wing. Before a numbered rib list is available, enter the attachment rib number directly. Create FEM verifies the selected numbers against the new layout; existing engine definitions are preserved for review. Selecting a different rib changes its attachment location, while the engine centre stays at its entered coordinates.',
    'Enabled engines contribute mass and inertia to the FE model. Their inertial loads use each load case\'s acceleration when structural inertia is enabled. Disable an engine to omit it from the FEM without deleting its definition. Engine definitions are saved with the Study. Create FEM and rerun the analysis after making changes.'
  ];

  function normalize(value) {
    if (!Array.isArray(value) || value.length > 100) throw Error('Define at most 100 engines.');
    const names = new Set();
    return value.map((raw, index) => {
      if (!raw || typeof raw !== 'object' || Array.isArray(raw) || Object.keys(raw).some(key => !(key in defaults)))
        throw Error('Engine ' + (index + 1) + ': unknown engine setting.');
      const row = { ...defaults, ...raw };
      if (typeof row.name !== 'string' || !row.name.trim() || [...row.name].length > 80) throw Error('Engine ' + (index + 1) + ': enter a name of 1 to 80 characters.');
      row.name = row.name.trim();
      if (names.has(row.name)) throw Error('Engine names must be distinct: ' + row.name + '.');
      names.add(row.name);
      if (typeof row.enabled !== 'boolean') throw Error(row.name + ': Include in FEM must be on or off.');
      for (const key of ['x', 'y', 'z', 'mass', 'length', 'aerodynamic_diameter', 'aft_xc', 'E', 'G', 'A', 'I1', 'I2', 'J', 'mount_mass_kg', ...mountPositive])
        if (typeof row[key] !== 'number' || !Number.isFinite(row[key])) throw Error(row.name + ': enter a finite ' + key + ' value.');
      if (!(row.mass > 0) || !(row.length > 0)) throw Error(row.name + ': engine mass and length must be positive.');
      if (row.aerodynamic_diameter < 0) throw Error(row.name + ': aerodynamic diameter must be zero or positive.');
      for (const key of ['E', 'G', 'A', 'I1', 'I2', 'J'])
        if (!(row[key] > 0)) throw Error(row.name + ': beam ' + key + ' must be positive.');
      if (row.aft_xc < 0 || row.aft_xc > 1) throw Error(row.name + ': aft attachment x/c must be between 0 and 1.');
      if (![1,3,5].includes(row.aft_patch_nodes)) throw Error(row.name + ': choose 1, 3 or 5 aft rib nodes.');
      if (!Number.isFinite(row.aft_cap_length_m) || row.aft_cap_length_m < 0)
        throw Error(row.name + ': enter a finite aft cap length of zero or more metres.');
      if (!['rigid','elastic'].includes(row.mount_model)) throw Error(row.name + ': select rigid or elastic engine mounts.');
      if (row.mount_mass_kg < 0) throw Error(row.name + ': total mount mass must be zero or positive.');
      if (row.mount_model === 'rigid' && row.mount_mass_kg > 0) throw Error(row.name + ': select elastic mounts or enter zero additional mount mass.');
      for (const key of mountPositive)
        if (!(row[key] > 0)) throw Error(row.name + ': ' + key + ' must be positive.');
      for (const key of ['front_rib', 'aft_rib'])
        if (!Number.isInteger(row[key]) || row[key] < AUTOMATIC) throw Error(row.name + ': select an attachment rib number, or 0 for the rib in line with the engine.');
      return row;
    });
  }

  function canonical(value) {
    return value.map(raw => {
      const row = { ...defaults, ...raw };
      if (typeof row.name === 'string') row.name = row.name.trim();
      return Object.keys(row).sort().map(key => [key, row[key]]);
    });
  }

  function aerodynamicGeometry(value) {
    return normalize(value).filter(row => row.enabled && row.aerodynamic_diameter > 0)
      .map(({name,x,y,z,length,aerodynamic_diameter}) => ({name,x,y,z,length,aerodynamic_diameter}));
  }

  // Engine renames/removals can also update the thrust assignments. Keep any
  // other pending change (especially geometry or a different case) in Auto.
  function engineEditOnly(before, after) {
    if (!before || !after || before === after) return false;
    const previous = JSON.parse(before), draft = JSON.parse(after);
    const engines = fields => JSON.stringify(fields.find(([key]) => key === KEY));
    if (engines(previous) === engines(draft)) return false;
    const signature = fields => JSON.stringify(fields
      .filter(([key]) => key !== KEY && key !== 'loads.engine_thrust')
      .map(([key, value]) => key === 'loads.cases'
        ? [key, value.map(row => row.filter(([field]) => field !== 'engine_thrust'))] : [key, value]));
    return signature(previous) === signature(draft);
  }

  // Both linear shape functions have positive weight on a segment with
  // nonzero overlap. A pad ending exactly at a GRID stops at that GRID.
  function aftCapNodes(row, rib, index) {
    if (!row.aft_cap_length_m) return [rib.lower];
    const span = rib.lower_span, label = row.name + ': aft cap at R' + (index + 1);
    const center = span?.find(([node]) => node === rib.lower)?.[1];
    if (!Number.isFinite(center) || span.length < 2)
      throw Error(label + ' needs lower cap coordinates. Create FEM to refresh the wing mesh.');
    const first = span[0][1], last = span[span.length-1][1], half = row.aft_cap_length_m / 2;
    const tol = 64 * Number.EPSILON * Math.max(1, Math.abs(first), Math.abs(center), Math.abs(last), half);
    const direction = last > first ? 1 : -1;
    if (!(half > tol)) throw Error(label + ' needs a larger pad length to resolve it on this wing.');
    if (Math.min(direction * (center - first), direction * (last - center)) + tol < half)
      throw Error(label + ' needs half the pad length on each side. Reduce the length or choose an aft rib farther from the root and tip.');
    const nodes = [];
    let covered = 0;
    for (let i = 1; i < span.length; i++) {
      const a = direction * (span[i-1][1] - center), b = direction * (span[i][1] - center);
      if (!(b - a > tol)) throw Error(label + ' requires strictly monotone BASIC Y coordinates.');
      const overlap = Math.min(b, half) - Math.max(a, -half);
      if (overlap > tol) {
        covered += overlap;
        nodes.push(span[i-1][0], span[i][0]);
      }
    }
    if (Math.abs(covered / row.aft_cap_length_m - 1) > 1e-11)
      throw Error(label + ' cannot resolve this pad length on the current mesh.');
    return nodes;
  }

  // Use the generator's actual cap GRIDs and lower-surface candidates. A
  // strict comparison breaks distance ties in the same order as Julia.
  function previewGeometry(rows, ribs) {
    const nearest = (items, distance) => items.reduce((best, item) => distance(item) < distance(best) ? item : best);
    return normalize(rows).filter(row => row.enabled).map(row => {
      if (ribs.length < 3) throw Error(row.name + ': the two attachments require an interior rib.');
      const mounts = ['front', 'aft'].map(kind => {
        const side = kind === 'front' ? 'upper' : 'lower', requested = row[kind + '_rib'];
        const index = requested ? requested - 1 : ribs.indexOf(nearest(ribs.slice(1, -1), r => Math.abs(r[side + '_y'] - row.y)));
        if (index <= 0 || index >= ribs.length - 1) throw Error(row.name + ': choose an interior ' + kind + ' attachment rib.');
        const nodes = [index - 1, index + 1].flatMap(i => kind === 'aft' ? aftCapNodes(row, ribs[i], i) : [ribs[i].upper]);
        if (kind === 'aft') {
          const candidates = ribs[index].candidates, count = row.aft_patch_nodes;
          if (candidates.length < count) throw Error(row.name + ': R' + (index + 1) + ' has only ' + candidates.length +
            ' lower nodes. Reduce the aft patch width or refine the chordwise mesh.');
          const center = candidates.indexOf(nearest(candidates, candidate => Math.abs(candidate[1] - row.aft_xc)));
          const start = Math.max(0, Math.min(center - Math.floor(count / 2), candidates.length - count));
          nodes.push(...candidates.slice(start,start + count).map(candidate => candidate[0]));
        }
        return {kind, nodes:[...new Set(nodes)], rib:index + 1, rib_automatic:!requested};
      });
      return {...row, mounts};
    });
  }

  // Draft geometry has no analysis IDs. Leave the last generated model and
  // any retained solution intact until the user synchronizes or runs it.
  function renderPreview(B, state, rows, markerRadius) {
    const source = state.data.engine_structure, engines = previewGeometry(rows, source.mount_ribs);
    const layers = ['ENGINE_BEAMS', 'ENGINE_ATTACHMENTS', 'ENGINE_MASSES', 'ENGINE_MOUNTS'];
    const originalNodes = new Set(source.engines.flatMap(row => [...row.beam_nodes, ...(row.mounts || []).map(m => m.ref)]));
    const meshes = [], point = n => B.Vector3.FromArray(state.baseline, 3 * n);
    function add(mesh, layer, hex) {
      mesh.parent = state.root; mesh.isPickable = false;
      const color = B.Color3.FromHexString(hex);
      if (mesh instanceof B.LinesMesh) mesh.color = color;
      else {
        const material = new B.StandardMaterial(mesh.name + '-material', state.scene);
        material.diffuseColor = color; material.emissiveColor = color.scale(.3);
        mesh.material = material;
      }
      meshes.push({mesh,layer}); return mesh;
    }
    function originals(show) {
      for (const name of layers) {
        const layer = state.layers.get(name);
        for (const mesh of layer?.meshes || []) mesh.setEnabled(show && layer.visible);
      }
      if (originalNodes.size && state.layers.get('NODES')?.meshes.length)
        for (const marker of state.markers) if (marker.kind === 'NODES' && originalNodes.has(marker.node))
          marker.mesh.setEnabled(show && state.layers.get('NODES').visible);
    }
    function sync() {
      originals(false);
      for (const {mesh,layer} of meshes) mesh.setEnabled(state.layers.get(layer)?.visible !== false);
    }
    function dispose() {
      for (const {mesh} of meshes) mesh.dispose(false,true);
      originals(true);
    }
    try {
      engines.forEach((row,i) => {
        const name = 'engine-preview-' + i, center = new B.Vector3(row.y,row.z,row.x);
        const half = row.length / 2, aft = center.add(new B.Vector3(0,0,half));
        const diameter = Math.max(2e-8, Math.min(state.diag * .012, row.length * .07));
        const beam = add(B.MeshBuilder.CreateCylinder(name + '-beam',{height:row.length,diameter,tessellation:24},state.scene),layers[0],'#dc2638');
        beam.rotation.x = Math.PI / 2; beam.position.copyFrom(center);
        const lines = row.mounts.flatMap(m => m.nodes.map(n => [m.kind === 'front' ? center : aft,point(n)]));
        add(B.MeshBuilder.CreateLineSystem(name + '-mounts',{lines},state.scene),layers[1],'#f4b8d6');
        add(B.MeshBuilder.CreateSphere(name + '-cg',{diameter:Math.max(diameter*1.35,2*markerRadius),segments:10},state.scene),
          layers[2],'#ddc2ff').position.copyFrom(center);
        if (row.mount_model === 'elastic') {
          for (const [station, position] of [['front', center], ['aft', aft]]) {
            const size = Math.max(diameter*1.35,2*markerRadius);
            add(B.MeshBuilder.CreateTorus(name + '-' + station + '-mount',
              {diameter:size*1.6, thickness:size*.22, tessellation:24},state.scene),layers[3],'#ffb84d').position.copyFrom(position);
            if (row.mount_mass_kg > 0)
              add(B.MeshBuilder.CreateSphere(name + '-' + station + '-mass',{diameter:size,segments:10},state.scene),
                layers[2],'#ddc2ff').position.copyFrom(position);
          }
        }
        if (row.aerodynamic_diameter > 0) {
          // Octagon orientation matches engine_aerodynamic_patches.
          const ring = sign => Array.from({length:8},(_,j) => {
            const a = Math.PI*(1-2*j)/8, r = row.aerodynamic_diameter/2;
            return center.add(new B.Vector3(r*Math.cos(a),r*Math.sin(a),sign*half));
          });
          const a = ring(-1), b = ring(1);
          const wire = [[...a,a[0]],[...b,b[0]],...a.map((p,j) => [p,b[j]])];
          add(B.MeshBuilder.CreateLineSystem(name + '-tube',{lines:wire},state.scene),layers[0],'#67c6ef');
        }
      });
      sync();
      return {engines, meshes, sync, dispose, preview:true};
    } catch (error) { dispose(); throw error; }
  }

  function install(host, { onEdit = () => {}, onHelp, readRibs = () => [], readModel = () => null, isLocked = () => false, createFEM, onRename = () => {}, onRemove = () => {} } = {}) {
    const doc = host.ownerDocument, stored = doc.getElementById('p-' + KEY);
    if (!stored) return null;
    const heading = host.querySelector('.parameter-heading h2');
    if (heading) heading.textContent = 'Engine / pylon';
    const make = (tag, cls, text) => {
      const node = doc.createElement(tag);
      if (cls) node.className = cls;
      if (text !== undefined) node.textContent = text;
      return node;
    };
    const editor = make('section', 'engine-editor'), intro = make('p', 'group-note',
      'Define the engine mass, location and flexible beam stiffness, with front and aft attachments to the wing box.'),
      help = make('button', 'mini', '?'), pickerLabel = make('label', 'engine-picker', 'Engine to edit'),
      picker = make('select'), add = make('button', 'mini primary', '+ Add engine'),
      error = make('p', 'engine-error'), status = make('p', 'pick-note'), list = make('div', 'engine-list'),
      footer = make('div', 'engine-actions'), create = make('button', 'mini primary', 'Create FEM');
    editor.id = 'engine-editor'; picker.id = 'engine-edit'; add.id = 'engine-add'; create.id = 'engine-create-fem';
    help.type = add.type = create.type = 'button';
    help.setAttribute('aria-label', 'Help: engine and pylon idealisation'); help.title = HELP.join('\n\n');
    help.onclick = () => onHelp?.({ title: 'Engine and pylon idealisation', paragraphs: HELP });
    picker.setAttribute('aria-label', 'Engine to edit'); picker.dataset.parameterLockExempt = 'true';
    create.dataset.parameterLockExempt = 'true'; create.title = 'Rebuild the complete finite element model with the current engine definitions.';
    error.setAttribute('role', 'alert'); error.hidden = true; status.setAttribute('role', 'status');
    const headingHelp = host.querySelector('.parameter-heading .help-icon');
    if (headingHelp) { headingHelp.title = help.title; headingHelp.onclick = help.onclick; }
    else intro.append(' ', help);
    pickerLabel.append(picker); footer.append(create);
    editor.append(intro, pickerLabel, add, status, error, list, footer); host.append(editor);
    let rows = [], selected = null, initialError = '', destroyed = false;
    const numeric = input => input.value.trim() === '' ? null : (globalThis.WingNumericInputs?.value(input) ?? Number(input.value));
    const fromDisplay = (key, input) => { const value = numeric(input); return value === null ? null : ['E', 'G'].includes(key) ? Number((value * 1e9).toPrecision(15)) : value; };
    function drafts() {
      return rows.map(row => Object.fromEntries(Object.entries(row.inputs).map(([key, input]) =>
        [key, key==='name'?row.committedName:typeof defaults[key] === 'boolean' ? input.checked : typeof defaults[key] === 'number' ? fromDisplay(key, input) : input.value])));
    }
    function ribs() {
      try { return (readRibs() || []).filter(rib => Number.isInteger(rib.index) && rib.index > 0 && Number.isFinite(rib.eta)); }
      catch (_) { return []; }
    }
    function choose(row) {
      selected = rows.includes(row) ? row : rows[0] || null;
      picker.replaceChildren();
      for (const [index, item] of rows.entries()) {
        const name = item.inputs.name.value.trim() || 'Unnamed engine';
        const option = make('option', '', name + (item.inputs.enabled.checked ? '' : ' (disabled)'));
        option.value = String(index); picker.append(option); item.box.hidden = item !== selected;
      }
      picker.value = selected ? String(rows.indexOf(selected)) : '';
      picker.disabled = !rows.length; pickerLabel.hidden = !rows.length;
    }
    picker.onchange = () => choose(rows[Number(picker.value)]);
    function check() {
      let message = initialError;
      try {
        if (!message) {
          const normalized = normalize(drafts()), available = new Set(ribs().map(rib => rib.index));
          if (available.size) for (const row of normalized.filter(row => row.enabled))
            for (const key of ['front_rib', 'aft_rib'])
              if (row[key] !== AUTOMATIC && !available.has(row[key])) throw Error(row.name + ': selected ' + (key === 'front_rib' ? 'front' : 'aft') + ' attachment R' + row[key] + ' is not in the current FEM. Select an available rib.');
        }
      } catch (exception) { message = exception.message; }
      host.dataset.invalidMessage = message; error.textContent = message; error.hidden = !message;
      return message;
    }
    function sync() {
      initialError = ''; stored.value = JSON.stringify(drafts()); choose(selected); check(); updateStatus(); onEdit(KEY);
    }
    function choice(parent, row, key, label, tip, options) {
      const wrap = make('label', '', label), input = make('select');
      input.dataset.engineField = key; input.setAttribute('aria-label', label); input.title = tip;
      for (const [value, text] of options) {
        const option = make('option', '', text); option.value = String(value); input.append(option);
      }
      input.value = String(row.value[key]);
      input.onchange = () => { if (!isLocked()) { updateMountFields(row); sync(); } };
      row.inputs[key] = input; wrap.append(input); parent.append(wrap);
    }
    function updateMountFields(row) {
      // Keep erroneous inputs accessible so a model switch cannot silently
      // discard mount mass or strand an invalid value behind a hidden field.
      row.elastic.hidden = row.inputs.mount_model.value === 'rigid' &&
        numeric(row.inputs.mount_mass_kg) === 0 && mountPositive.every(key => numeric(row.inputs[key]) > 0);
    }
    function field(parent, row, key, label, tip) {
      const wrap = make('label', '', label), input = make('input');
      input.type = typeof defaults[key] === 'boolean' ? 'checkbox' : typeof defaults[key] === 'number' ? 'number' : 'text';
      input.dataset.engineField = key; input.setAttribute('aria-label', label); input.title = tip || '';
      if (input.type === 'checkbox') { wrap.className = 'layer'; input.checked = row.value[key]; wrap.prepend(input); }
      else {
        input.value = ['E', 'G'].includes(key) ? row.value[key] / 1e9 : row.value[key];
        input.step = key.endsWith('_rib') || key === 'mass' ? '1' : ['A', 'I1', 'I2', 'J'].includes(key) ? 'any' : '.1';
        if (['mass', 'length', 'E', 'G', 'A', 'I1', 'I2', 'J'].includes(key)) input.min = '0.000000000001';
        if (key === 'aerodynamic_diameter' || key === 'aft_cap_length_m') { input.min = '0'; input.step = 'any'; }
        if (key.startsWith('mount_')) { input.min = key === 'mount_mass_kg' ? '0' : '0.000000000001'; input.step = 'any'; }
        if (key.endsWith('_rib')) input.min = String(AUTOMATIC);
        if (key === 'aft_xc') { input.min = '0'; input.max = '1'; }
        wrap.append(input);
      }
      row.inputs[key] = input; parent.append(wrap);
      input.addEventListener('input', () => { if (!isLocked()) {
        row.legend.textContent = row.inputs.name.value.trim() || 'Engine';
        // Keep the engine's committed identity during typing. A rename and all
        // load-case references are committed together on change/blur.
        if(key==='name'){choose(selected);return;}
        sync(); updateInertia(row);
      } });
      if(key==='name'){
        const commitName=()=>{
        if(isLocked())return;
        const next=input.value.trim(),previous=row.committedName;
        if(!next||[...next].length>80||rows.some(other=>other!==row&&other.inputs.name.value.trim()===next)){
          input.value=previous;row.legend.textContent=previous;choose(selected);
          initialError='Use a distinct engine name of 1 to 80 characters; the previous name and thrust assignments were kept.';check();return;
        }
        if(next===previous){input.value=previous;return;}
        try{onRename(previous,next);row.committedName=next;sync();}
        catch(exception){input.value=previous;row.legend.textContent=previous;sync();initialError=exception.message;check();}
        };
        input.addEventListener('change',commitName);
        input.addEventListener('blur',commitName);
      }
      return input;
    }
    // The rib that an automatic attachment has in the current FEM, when the model reports it.
    function automaticRib(row, key) {
      try {
        const engine = (readModel()?.engines || []).find(item => item.name === row.committedName);
        const mount = (engine?.mounts || []).find(item => item.kind === (key === 'front_rib' ? 'front' : 'aft'));
        return mount?.rib_automatic === true && Number.isInteger(mount.rib) ? mount.rib : null;
      } catch (_) { return null; }
    }
    function updateRibChoices(row, catalog) {
      for (const key of ['front_rib', 'aft_rib']) {
        const select = row.selects[key], value = row.inputs[key].value;
        // A missing/stale catalog must not make an attachment impossible to
        // edit (or require generating an engine with the wrong attachment).
        // Retain a direct rib-number input until the draft/FEM catalog returns.
        row.inputs[key].type = catalog.length ? 'hidden' : 'number';
        select.hidden = !catalog.length;
        const options = catalog.map(rib => [String(rib.index), 'R' + rib.index + ' · eta ' + Number(rib.eta.toPrecision(4))]);
        if (value !== String(AUTOMATIC) && !catalog.some(rib => String(rib.index) === value)) options.unshift([value, 'R' + value + (catalog.length ? ' · unavailable' : ' · awaiting FEM')]);
        const inUse = automaticRib(row, key);
        options.unshift([String(AUTOMATIC), 'Automatic · rib in line with the engine' + (value === String(AUTOMATIC) && inUse ? ' (R' + inUse + (readModel()?.preview?' in preview)':' in the current FEM)') : '')]);
        const signature = JSON.stringify(options);
        // Ordinary field edits call refresh. Do not rebuild an unchanged
        // native list while the user is choosing a rib with mouse/keyboard.
        if (select.dataset.options !== signature) {
          select.replaceChildren();
          for (const [number, label] of options) {
            const option = make('option', '', label); option.value = number; select.append(option);
          }
          select.dataset.options = signature;
        }
        select.value = value; select.disabled = isLocked() || !catalog.length;
      }
    }
    function updateInertia(row) {
      const mass = numeric(row.inputs.mass), length = numeric(row.inputs.length), inertia = mass * length * length / 12;
      row.inertia.textContent = mass > 0 && length > 0 && Number.isFinite(inertia)
        ? 'Lumped CG inertia · Ixx = 0; Iyy = Izz = ' + Number(inertia.toPrecision(6)) + ' kg·m² (slender-line estimate).'
        : 'Enter positive mass and length to calculate the engine inertia.';
    }
    function append(value) {
      const box = make('fieldset', 'engine-card'), legend = make('legend', '', value.name), identity = make('div', 'engine-grid'),
        location = make('fieldset', 'engine-fields'), locationTitle = make('legend', '', 'Engine centre / centre of gravity'), locationGrid = make('div', 'engine-grid'),
        beam = make('fieldset', 'engine-fields'), beamTitle = make('legend', '', 'Engine mass and beam length'), beamGrid = make('div', 'engine-grid'),
        stiffness = make('fieldset', 'engine-fields'), stiffnessTitle = make('legend', '', 'Flexible beam stiffness'), stiffnessGrid = make('div', 'engine-grid'),
        attachments = make('fieldset', 'engine-fields'), attachmentTitle = make('legend', '', 'Wing-box attachments'), attachmentGrid = make('div', 'engine-grid'),
        inertia = make('p', 'pick-note'), remove = make('button', 'mini ghost', 'Remove engine');
      const elastic = make('fieldset', 'engine-fields'), mountGrid = make('div', 'engine-grid');
      const row = { value, box, legend, inputs: {}, selects: {}, inertia, remove, elastic, committedName:value.name.trim() }; rows.push(row);
      field(identity, row, 'name', 'Name', 'Distinct engine name used in the model and Study.');
      field(identity, row, 'enabled', 'Include engine', 'Off preserves this engine definition but omits its structure, mass and aerodynamic tube.');
      for (const key of ['x', 'y', 'z']) field(locationGrid, row, key, 'BASIC ' + key.toUpperCase() + ' (m)', 'Engine beam midpoint and centre of gravity in the BASIC model coordinate system, in metres. X follows the line of flight; Y is spanwise; Z is normal to the reference planform.');
      field(beamGrid, row, 'mass', 'Engine mass (kg)', 'Complete engine mass concentrated once at the CG. Slender-line inertia is estimated from this mass and the beam length; the elastic beam elements are massless.');
      field(beamGrid, row, 'length', 'Engine length (m)', 'Full beam length along BASIC X, centred at the engine CG and split into two flexible CBAR elements.');
      field(beamGrid, row, 'aerodynamic_diameter', 'Aerodynamic diameter (m)', 'Distance across opposite corners of the open octagonal tube. It follows the engine length along BASIC X. Vortex-lattice forces and moments act at the engine CG. Set to 0 to omit the tube.');
      for (const [key, label, tip] of [
        ['E', 'Young\'s modulus E (GPa)', 'Elastic modulus used for axial and bending stiffness. Saved in Pa. Default 70 GPa is an example; use equivalent engine-beam data.'],
        ['G', 'Shear modulus G (GPa)', 'Shear modulus used for torsional stiffness GJ. Saved in Pa. Default 26 GPa is an example.'],
        ['A', 'Area A (m²)', 'Equivalent beam cross-sectional area for axial stiffness EA. The entered engine mass is independent of this area.'],
        ['I1', 'I1 about Z (m⁴)', 'Equivalent second moment of area about BASIC Z, for bending in the XY plane. Its bending stiffness is E times I1.'],
        ['I2', 'I2 about Y (m⁴)', 'Equivalent second moment of area about BASIC Y, for bending in the XZ plane. Its bending stiffness is E times I2.'],
        ['J', 'Torsional constant J (m⁴)', 'Saint-Venant torsional constant of the equivalent beam section. Torsional stiffness is G times J, independent of its CG mass inertia.']
      ]) field(stiffnessGrid, row, key, label, tip);
      for (const [key, label, tip] of [
        ['front_rib', 'Front attachment rib', 'Automatic (0) uses the rib in line with the engine, nearest its BASIC Y. Connect the beam midpoint / CG to the upper front-spar-cap nodes at the immediately adjacent physical ribs inboard and outboard. The nominal rib and intermediate mesh nodes are excluded; choose an interior physical rib.'],
        ['aft_rib', 'Aft attachment rib', 'Automatic (0) uses the rib in line with the engine, nearest its BASIC Y. Connect the aft beam end to the lower front-spar cap stations at the immediately adjacent physical ribs on each side of this rib, plus its lower-surface patch at the specified aft x/c.']
      ]) {
        const input = field(attachmentGrid, row, key, label, tip), select = make('select'); input.type = 'hidden';
        select.dataset.engineRib = key; select.setAttribute('aria-label', label); select.title = tip; input.parentElement.append(select); row.selects[key] = select;
        select.onchange = () => { if (!isLocked()) { input.value = select.value; sync(); } };
      }
      field(attachmentGrid, row, 'aft_xc', 'Aft attachment x/c', 'Fraction of the complete local aerodynamic chord measured from the leading edge. Selects the nearest existing lower-surface node on the aft rib, including the nearest box boundary if outside the box. Inspect the aft RBE3 for requested and actual x/c; refine the rib mesh for a closer point.');
      choice(attachmentGrid, row, 'aft_patch_nodes', 'Aft rib nodes',
        'Consecutive lower-rib nodes sharing one unit of weight. The selected patch must fit on the actual mesh.',
        [[1, '1 node'], [3, '3 nodes'], [5, '5 nodes']]);
      field(attachmentGrid, row, 'aft_cap_length_m', 'Aft cap length (m)',
        'Full length along BASIC Y centred at each adjacent lower front-spar cap station. Zero uses one node per station. Each half must fit within its rib bay.');
      choice(attachmentGrid, row, 'mount_model', 'Mount model',
        'Choose direct RBE3 connections or add a six-direction elastic connection at both engine stations.',
        [['rigid', 'Rigid · direct'], ['elastic', 'Elastic · CBUSH']]);
      for (const [key,label,tip] of [
        ['mount_k_translation','Translation (N/m)','Stiffness per BASIC translation at each mount.'],
        ['mount_k_rotation','Rotation (N·m/rad)','Stiffness per BASIC rotation at each mount.'],
        ['mount_force_allowable_N','Allowable force (N)','Allowable resultant force at each mount.'],
        ['mount_moment_allowable_Nm','Allowable moment (N·m)','Allowable resultant moment at each mount.'],
        ['mount_mass_kg','Total mount mass (kg)','Additional mass split equally between the two wing-side reference points.']
      ]) field(mountGrid, row, key, label, tip);
      elastic.append(make('legend', '', 'Elastic mounts'), mountGrid, make('p', 'group-note',
        'Both mounts use the same stiffnesses and limits. Replace the examples with verified values. Extra mass is split equally between the two wing-side points.'));
      updateMountFields(row);
      remove.type = 'button'; remove.title='Remove this engine and its thrust assignments from every load case.';
      remove.onclick = () => { if (isLocked()) return;
        try{onRemove(row.committedName);}catch(exception){initialError=exception.message;check();return;}
        rows = rows.filter(item => item !== row); box.remove(); sync(); refresh(); };
      location.append(locationTitle, locationGrid); beam.append(beamTitle, beamGrid, inertia); stiffness.append(stiffnessTitle, stiffnessGrid); attachments.append(attachmentTitle, attachmentGrid);
      box.append(legend, identity, location, beam, stiffness, attachments, elastic, remove); list.append(box); updateInertia(row); return row;
    }
    function updateStatus() {
      const active = drafts().filter(row => row.enabled), count = active.length;
      status.textContent = (count ? count + ' engine' + (count === 1 ? '' : 's') + ' enabled. ' : 'No engines included in the FEM. ') +
        (ribs().length ? 'Attachment choices use the numbered physical ribs; Automatic takes the rib in line with the engine. ' : 'Rib 0 is automatic, the rib in line with the engine; or enter front and aft rib numbers, which Create FEM verifies against the wing layout. ') +
        (readModel()?.preview ? 'Engine preview on the current wing. Create FEM or run the analysis to update loads and masses.' : 'Create FEM and rerun the analysis after editing.');
    }
    function setCreateAction({hidden=false,disabled=false}={}) {
      create.hidden=footer.hidden=hidden===true;
      create.disabled=disabled===true;
    }
    function refresh() {
      if (destroyed) return;
      const catalog = ribs(), locked = isLocked(); add.disabled = locked;
      for (const row of rows) {
        for (const input of Object.values(row.inputs)) input.disabled = locked;
        row.remove.disabled = locked; updateRibChoices(row, catalog); updateInertia(row); updateMountFields(row);
      }
      choose(selected); check(); updateStatus();
    }
    add.onclick = () => {
      if (isLocked()) return;
      const names = new Set(rows.map(row => row.inputs.name.value.trim())); let index = 1;
      while (names.has('Engine ' + index)) index++;
      selected = append({ ...defaults, name: 'Engine ' + index });
      sync(); refresh();
    };
    create.onclick = () => {
      try { const message = check(); if (message) throw Error(message); createFEM?.(); }
      catch (exception) { error.textContent = exception.message; error.hidden = false; }
    };
    try {
      const values = JSON.parse(stored.value || '[]');
      if (!Array.isArray(values)) throw Error('Engine definitions must be a list.');
      if (values.length > 100 || values.some(value => !value || typeof value !== 'object' || Array.isArray(value) || Object.keys(value).some(key => !(key in defaults))))
        throw Error('Engine definitions contain unknown settings or exceed the 100-engine limit.');
      for (const value of values) append({ ...defaults, ...value });
    } catch (exception) { initialError = exception.message; }
    host.addEventListener('parameterlockchange', refresh); refresh();
    return {
      refresh, setCreateAction, readDrafts: () => ({ [KEY]: drafts() }),
      assertValidDraft() {
        // Saving by keyboard may occur before blur. Finish a pending rename
        // through the same atomic path used by the visible name control.
        for(const row of rows)if(row.inputs.name.value.trim()!==row.committedName)
          row.inputs.name.dispatchEvent(new doc.defaultView.Event('change',{bubbles:true}));
        const message = check(); if (message) throw Error(message);
      },
      destroy() { destroyed = true; host.removeEventListener('parameterlockchange', refresh); editor.remove(); }
    };
  }
  return { KEY, defaults, HELP, normalize, canonical, aerodynamicGeometry, engineEditOnly, previewGeometry, renderPreview, install };
});
