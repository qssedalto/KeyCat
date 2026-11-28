// Stylized Switch 2 Pro-style controller. Original geometry; no external assets.
'use strict';
(() => {
  const { V, approach } = K;
  const group = new THREE.Group();
  // Face the player (the cat), not the viewer. Lift clear of the hind paws.
  group.position.set(0.02, 0.76, 0.70);
  group.rotation.set(0.16, Math.PI, 0);
  group.scale.setScalar(0.94);
  group.visible = false;
  K.scene.add(group);
  const sphere = new THREE.SphereGeometry(1, 24, 16);
  const edge = K.flat('#252a31');
  function oval(parent, x,y,z, sx,sy,sz, mat, tilt=0) {
    const mesh = new THREE.Mesh(sphere, mat);
    mesh.position.set(x,y,z); mesh.scale.set(sx,sy,sz); mesh.rotation.y = tilt;
    parent.add(mesh); return mesh;
  }
  // One continuous, rounded shell instead of intersecting ellipsoids.
  // Shape coordinates are controller-local X and -Z; extrusion points up (+Y).
  const outline = new THREE.Shape();
  outline.moveTo(-.34,.22);
  outline.bezierCurveTo(-.46,.23,-.50,.13,-.51,.025);
  outline.bezierCurveTo(-.54,-.11,-.59,-.26,-.51,-.35);
  outline.bezierCurveTo(-.44,-.43,-.34,-.36,-.285,-.23);
  outline.bezierCurveTo(-.23,-.11,-.15,-.13,0,-.13);
  outline.bezierCurveTo(.15,-.13,.23,-.11,.285,-.23);
  outline.bezierCurveTo(.34,-.36,.44,-.43,.51,-.35);
  outline.bezierCurveTo(.59,-.26,.54,-.11,.51,.025);
  outline.bezierCurveTo(.50,.13,.46,.23,.34,.22);
  outline.quadraticCurveTo(0,.19,-.34,.22);
  outline.closePath();
  function shellLayer(y,depth,bevel,top,side,scale=1) {
    const g=new THREE.ExtrudeGeometry(outline,{depth,bevelEnabled:true,bevelThickness:bevel,bevelSize:bevel,bevelSegments:3,curveSegments:20,steps:1});
    g.rotateX(-Math.PI/2);
    const mesh=new THREE.Mesh(g,[K.flat(top),K.flat(side)]);
    mesh.scale.set(scale,1,scale); mesh.position.y=y; group.add(mesh); return mesh;
  }
  // Thin pale perimeter separates the controller from dark fur; it is not a white body.
  shellLayer(-.079,.025,.020,'#a6aab0','#9ca0a8',1.026);
  shellLayer(-.061,.128,.020,'#484d56','#30353d');
  // Small center mark and shoulder housings; no large floating center oval.
  for(const side of [-1,1]) {
    oval(group,side*.35,.044,-.182,.15,.043,.055,edge);
  }
  const buttons = new Map(), pulses = new Map();
  const baseColor = new THREE.Color('#20242b'), pressColor = new THREE.Color('#a5d68a');
  function label(parent, name, y, size) {
    const canvas = document.createElement('canvas'); canvas.width=128; canvas.height=128;
    const ctx=canvas.getContext('2d'); ctx.clearRect(0,0,128,128);
    ctx.fillStyle='#eeeeef'; ctx.font='bold 66px sans-serif'; ctx.textAlign='center'; ctx.textBaseline='middle';
    ctx.fillText(name,64,66,112);
    const tex = new THREE.CanvasTexture(canvas); tex.minFilter=THREE.LinearFilter;
    const mesh=new THREE.Mesh(new THREE.PlaneGeometry(size,size),new THREE.MeshBasicMaterial({map:tex,transparent:true,depthWrite:false}));
    mesh.rotation.x=-Math.PI/2; mesh.position.y=y; parent.add(mesh);
  }
  function button(name,x,y,z,r=.038, mark=name) {
    const holder=new THREE.Group(); holder.position.set(x,y,z); group.add(holder);
    const mat=K.flat('#20242b');
    const mesh=new THREE.Mesh(new THREE.CylinderGeometry(r,r*1.08,.023,24),mat);
    holder.add(mesh); if(mark) label(holder,mark,.0125,r*1.65);
    buttons.set(name,{holder,mat,y,depth:0}); return holder;
  }
  for(const [n,x,z] of [['X',.32,-.145],['A',.403,-.062],['B',.32,.021],['Y',.237,-.062]]) button(n,x,.105,z,.036);
  // Connected D-pad with separate responsive directional faces.
  const dpad=new THREE.Mesh(new THREE.BoxGeometry(.065,.019,.065),edge);
  dpad.position.set(-.205,.099,.071); group.add(dpad);
  for(const [n,x,z,mark] of [['Up',-.205,.018,'▲'],['Right',-.152,.071,'▶'],['Down',-.205,.124,'▼'],['Left',-.258,.071,'◀']]) {
    const holder=button(n,x,.105,z,.027,mark);
    holder.children[0].geometry=new THREE.BoxGeometry(.053,.023,.053);
  }
  button('-',-.11,.106,-.13,.023,'−'); button('+',.11,.106,-.13,.023,'+');
  button('Capture',-.078,.106,.017,.021,'□'); button('Home',.078,.106,.017,.021,'⌂'); button('C',.078,.106,.082,.021,'C');
  for (const [name,x,z,y] of [['L',-.35,-.205,.077],['R',.35,-.205,.077],['ZL',-.44,-.197,.003],['ZR',.44,-.197,.003],['GL',-.43,.19,-.086],['GR',.43,.19,-.086]]) button(name,x,y,z,.041,name);
  const sticks=[];
  for(const [name,x,z] of [['L3',-.32,-.12],['R3',.24,.125]]) {
    oval(group,x,.096,z,.077,.016,.077,K.flat('#b7bbc2'));
    oval(group,x,.104,z,.067,.013,.067,edge);
    const pivot=new THREE.Group(); pivot.position.set(x,.105,z); group.add(pivot);
    const mat=K.flat('#20242b');
    const shaft=new THREE.Mesh(new THREE.CylinderGeometry(.025,.03,.061,16),edge); shaft.position.y=.027; pivot.add(shaft);
    oval(pivot,0,.055,0,.059,.021,.059,mat);
    oval(pivot,0,.067,0,.047,.010,.047,K.flat('#383d45'));
    sticks.push({name,pivot,mat,x,z,press:0});
  }
  // Grip targets follow the controller pose. Short pulses survive sub-frame down/up edges.
  const pawPulse=[0,0], left=new Set(['L','ZL','GL','L3','Up','Down','Left','Right','-','Capture']);
  function active(name,state) { return state.buttons.has(name) || (pulses.get(name)||0)>0; }
  K.nintendoProp={
    group,
    update(dt,visible) {
      group.visible=visible;
      const api=window.KeyCatNintendo, s=api.state;
      if(!visible) { pulses.clear(); pawPulse.fill(0); api.drainEdges(); return; }
      for(const e of api.drainEdges()) if(e.down) { pulses.set(e.name,.13); pawPulse[left.has(e.name)?0:1]=.13; }
      for(const [name,v] of pulses) { if(v<=dt)pulses.delete(name); else pulses.set(name,v-dt); }
      for(let i=0;i<2;i++)pawPulse[i]=Math.max(0,pawPulse[i]-dt);
      const a=s.axes;
      group.rotation.z += ((a[0]+a[2])*.035-group.rotation.z)*approach(10,dt);
      for(const [name,b] of buttons) {
        const on=active(name,s);
        b.depth += ((on?1:0)-b.depth)*approach(36,dt);
        b.holder.position.y=b.y-.012*b.depth;
        b.mat.color.copy(baseColor).lerp(pressColor,b.depth);
      }
      sticks.forEach((b,i)=>{
        b.pivot.rotation.z += (-a[i*2]*.37-b.pivot.rotation.z)*approach(20,dt);
        b.pivot.rotation.x += (-a[i*2+1]*.37-b.pivot.rotation.x)*approach(20,dt);
        b.press+=((active(b.name,s)?1:0)-b.press)*approach(35,dt);
        b.pivot.position.y=.105-.012*b.press;
        b.mat.color.copy(baseColor).lerp(pressColor,b.press);
      });
      group.updateMatrixWorld(true);
    },
    grip(side,out) {
      // Screen-left paw belongs to the cat's right hand after the 180° turn.
      const localSide=-side, i=localSide<0?0:1, s=window.KeyCatNintendo.state, a=s.axes;
      const down=[...s.buttons].some(n=>left.has(n)===(i===0));
      const tap=down || pawPulse[i]>0;
      return out.set(localSide*.495+a[i*2]*.022,.043-(tap ? .023 : 0),.19-a[i*2+1]*.022).applyMatrix4(group.matrixWorld);
    }
  };
})();
