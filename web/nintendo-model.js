// Original stylized Pro-style controller; local coordinates follow the player's view.
// Caps use opaque textures mapped onto their actual surfaces: no overlapping text planes.
'use strict';
(() => {
  const { approach } = K;
  const group = new THREE.Group();
  // Keyboard body W = 2.41. Photo-based controller target W ≈ 1.29–1.34.
  // The cat faces the camera: local +X (player right) is screen left;
  // local +Z (near the player) projects up. Keep all inputs in player coordinates.
  const gripHome=new THREE.Vector3(0.02,0.68,0.90);
  const floatHome=new THREE.Vector3(0.02,0.87,0.95);
  group.position.copy(floatHome);
  group.rotation.set(0.36, Math.PI, 0);
  group.scale.setScalar(1.03);
  group.visible = false;
  K.scene.add(group);
  // Photo reference: broad rounded shoulders, straight-ish lower face edge,
  // a deep open notch between two long rounded, downward-tapered handles.
  // Shape XY = player X and -Z. Extrusion is vertical after rotation.
  const outline = new THREE.Shape();
  outline.moveTo(-.30,.246);
  outline.bezierCurveTo(-.46,.25,-.54,.215,-.585,.095);
  outline.bezierCurveTo(-.625,-.015,-.62,-.19,-.615,-.32);
  outline.bezierCurveTo(-.61,-.435,-.555,-.484,-.485,-.469);
  outline.bezierCurveTo(-.41,-.457,-.367,-.361,-.33,-.28);
  outline.bezierCurveTo(-.31,-.24,-.285,-.226,-.23,-.226);
  outline.lineTo(.23,-.226);
  outline.bezierCurveTo(.285,-.226,.31,-.24,.33,-.28);
  outline.bezierCurveTo(.367,-.361,.41,-.457,.485,-.469);
  outline.bezierCurveTo(.555,-.484,.61,-.435,.615,-.32);
  outline.bezierCurveTo(.62,-.19,.625,-.015,.585,.095);
  outline.bezierCurveTo(.54,.215,.46,.25,.30,.246);
  outline.quadraticCurveTo(0,.255,-.30,.246);
  outline.closePath();
  function solid(shape,y,depth,bevel,top,side) {
    const geo = new THREE.ExtrudeGeometry(shape,{depth,bevelEnabled:true,
      bevelThickness:bevel,bevelSize:bevel,bevelSegments:5,curveSegments:28,steps:1});
    geo.rotateX(-Math.PI/2);
    const mesh=new THREE.Mesh(geo,[K.flat(top),K.flat(side)]);
    mesh.position.y=y; group.add(mesh); return mesh;
  }
  // Rounded black housing with an inset charcoal face, not a gray slab.
  solid(outline,-.085,.105,.026,'#34363a','#25282d');
  const face=new THREE.Shape();
  face.moveTo(-.31,.224);
  face.bezierCurveTo(-.46,.225,-.525,.17,-.541,.054);
  face.bezierCurveTo(-.556,-.049,-.519,-.162,-.425,-.191);
  face.quadraticCurveTo(0,-.207,.425,-.191);
  face.bezierCurveTo(.519,-.162,.556,-.049,.541,.054);
  face.bezierCurveTo(.525,.17,.46,.225,.31,.224);
  face.quadraticCurveTo(0,.23,-.31,.224);
  face.closePath();
  // Tiny bevel creates the real faceplate seam, no floating outline or white band.
  solid(face,.039,.010,.006,'#4d4c4e','#202124');
  // Subtle monochrome panel pattern based on the supplied special-edition finish.
  // It is deliberately abstract rather than a reproduction of the printed artwork.
  const pattern=document.createElement('canvas'); pattern.width=1024; pattern.height=512;
  const pctx=pattern.getContext('2d');
  pctx.fillStyle='#4d4c4e';pctx.fillRect(0,0,1024,512);
  pctx.strokeStyle='#454447';pctx.lineWidth=1;
  for(let k=0;k<7;k++){const x=19+k*148;pctx.strokeRect(x,12,134,488);
    for(let j=0;j<29;j++){const y=24+j*16;pctx.beginPath();pctx.moveTo(x+8,y);pctx.lineTo(x+18+((j*47+k*31)%108),y);pctx.stroke();}}
  pctx.fillStyle='#39383b';pctx.font='bold 54px sans-serif';pctx.fillText('REQUIEM',25,66);
  const panelTex=new THREE.CanvasTexture(pattern);
  panelTex.minFilter=THREE.LinearMipmapLinearFilter;panelTex.magFilter=THREE.LinearFilter;
  // Map the print to the actual top face; sides remain matte black.
  const panelMesh=group.children[group.children.length-1],g=panelMesh.geometry;
  const pp=g.attributes.position,uv=g.attributes.uv;
  for(let i=0;i<pp.count;i++)uv.setXY(i,.5+pp.getX(i)/1.12,.5-pp.getZ(i)/.46);
  uv.needsUpdate=true;panelMesh.material[0].color.set('#ffffff');panelMesh.material[0].map=panelTex;
  panelMesh.material[0].needsUpdate=true;

  const buttons = new Map(), pulses = new Map();
  const dark = new THREE.Color('#24272d'), lit = new THREE.Color('#739b72');
  const shoulderLit = new THREE.Color('#526657');
  const sphere = new THREE.SphereGeometry(1,24,16);
  function oval(parent,x,y,z,sx,sy,sz,material) {
    const mesh=new THREE.Mesh(sphere,material); mesh.position.set(x,y,z);
    mesh.scale.set(sx,sy,sz); parent.add(mesh); return mesh;
  }
  function capTexture(mark,pressed) {
    const canvas=document.createElement('canvas'); canvas.width=128; canvas.height=128;
    const ctx=canvas.getContext('2d');
    ctx.fillStyle=pressed?'#739b72':'#24272d'; ctx.fillRect(0,0,128,128);
    ctx.fillStyle='#f0f0ee'; ctx.font='600 79px sans-serif';
    ctx.textAlign='center'; ctx.textBaseline='middle';
    // Face the lettering toward the cat, as requested in the on-device visual review.
    // D-pad arrows keep pointing along their respective physical arms.
    if (/^[ABXYC]$/.test(mark) || mark === '⌂') {
      ctx.save();
      ctx.translate(64,64);
      ctx.rotate(Math.PI);
      ctx.fillText(mark,0,1,112);
      ctx.restore();
    } else {
      ctx.fillText(mark,64,65,112);
    }
    const tex=new THREE.CanvasTexture(canvas);
    tex.minFilter=THREE.LinearMipmapLinearFilter;
    tex.magFilter=THREE.LinearFilter;
    tex.anisotropy=Math.min(4,K.renderer.capabilities.getMaxAnisotropy());
    return tex;
  }
  // Canvas top is local -Z (away from the player); right is local +X.
  // Glyph-facing adjustment is handled in capTexture, independent of button placement.
  function capUV(geo,materialIndex,halfX,halfZ) {
    const p=geo.attributes.position, uv=geo.attributes.uv, idx=geo.index;
    const visited=new Set();
    for(const g of geo.groups) if(g.materialIndex===materialIndex) {
      for(let j=g.start;j<g.start+g.count;j++) {
        const i=idx?idx.getX(j):j;
        if(visited.has(i)) continue; visited.add(i);
        uv.setXY(i,.5+p.getX(i)/(2*halfX),.5-p.getZ(i)/(2*halfZ));
      }
    }
    uv.needsUpdate=true;
  }
  function button(name,x,y,z,r,mark='',square=false) {
    const holder=new THREE.Group(); holder.position.set(x,y,z); group.add(holder);
    const side=K.flat('#24272d'), top=K.flat('#24272d');
    const geo=square?new THREE.BoxGeometry(r*2,.025,r*2):new THREE.CylinderGeometry(r,r*1.06,.025,32);
    const topIndex=square?2:1;
    let normal=null, pressed=null;
    if(mark) {
      capUV(geo,topIndex,r,r);
      normal=capTexture(mark,false); pressed=capTexture(mark,true);
      top.color.set('#ffffff'); top.map=normal; top.needsUpdate=true;
    }
    const mats=Array(square?6:3).fill(side); mats[topIndex]=top;
    holder.add(new THREE.Mesh(geo,mats));
    buttons.set(name,{holder,side,top,normal,pressed,y,depth:0,on:false,contactY:.0125});
  }
  // Coordinates traced approximately from the supplied frontal photo, in player view.
  // Screen view after the group rotation: B above, X below, A left, Y right.
  for(const [n,x,z] of [['X',.355,-.151],['A',.454,-.068],['B',.365,.015],['Y',.251,-.065]])
    button(n,x,.078,z,.045,n);
  // D-pad is one physical cross; four independently responding arms and a fixed center.
  const cross=new THREE.Mesh(new THREE.BoxGeometry(.065,.026,.065),K.flat('#24272d'));
  cross.position.set(-.197,.078,.083);group.add(cross);
  for(const [n,x,z,mark] of [['Up',-.197,.018,'▲'],['Right',-.132,.083,'▶'],['Down',-.197,.148,'▼'],['Left',-.262,.083,'◀']])
    button(n,x,.078,z,.0325,mark,true);
  button('-',-.151,.076,-.161,.027,'−');button('+',.163,.076,-.161,.027,'+');
  button('Capture',-.068,.076,-.078,.025,'○',true);
  button('Home',.093,.076,-.078,.028,'⌂');
  // C is below and slightly right of the center line, not beside Home.
  button('C',.024,.076,.169,.026,'C',true);
  // Shoulder and trigger profiles follow the real two-tier wide curved paddles.
  // They are broad, shallow, not extra round buttons on the front face.
  function shoulder(name,side,y,z,width,depth,tilt) {
    const holder=new THREE.Group();holder.position.set(side*.38,y,z);holder.rotation.y=side*tilt;group.add(holder);
    const sh=new THREE.Shape(),w=width/2,d=depth/2,r=.024;
    sh.moveTo(-w+r,-d);sh.lineTo(w-r,-d);sh.quadraticCurveTo(w,-d,w,-d+r);
    sh.lineTo(w,d-r);sh.quadraticCurveTo(w,d,w-r,d);sh.lineTo(-w+r,d);
    sh.quadraticCurveTo(-w,d,-w,d-r);sh.lineTo(-w,-d+r);sh.quadraticCurveTo(-w,-d,-w+r,-d);
    const g=new THREE.ExtrudeGeometry(sh,{depth:.024,bevelEnabled:true,bevelThickness:.009,bevelSize:.009,bevelSegments:3,curveSegments:8});
    g.rotateX(-Math.PI/2);
    const mat=K.flat('#24272d');holder.add(new THREE.Mesh(g,mat));
    buttons.set(name,{holder,side:mat,top:mat,normal:null,pressed:null,y,depth:0,on:false,contactY:.033,shoulder:true});
  }
  shoulder('L',-1,.023,-.254,.29,.075,.07);
  shoulder('R',1,.023,-.254,.29,.075,.07);
  shoulder('ZL',-1,-.063,-.269,.255,.105,.12);
  shoulder('ZR',1,-.063,-.269,.255,.105,.12);
  // Rear grip switches are hidden under the shell from the front, as on the device.
  shoulder('GL',-1,-.112,.235,.11,.15,-.23);
  shoulder('GR',1,-.112,.235,.11,.15,-.23);
  const sticks=[];
  for(const [name,x,z] of [['L3',-.375,-.090],['R3',.205,.094]]) {
    oval(group,x,.060,z,.104,.015,.104,K.flat('#777679'));
    oval(group,x,.067,z,.090,.014,.090,K.flat('#292c32'));
    const pivot=new THREE.Group(); pivot.position.set(x,.072,z); group.add(pivot);
    const mat=K.flat('#24272d');
    const shaft=new THREE.Mesh(new THREE.CylinderGeometry(.039,.045,.054,24),K.flat('#25282e'));
    shaft.position.y=.024; pivot.add(shaft);
    oval(pivot,0,.048,0,.078,.024,.078,mat);
    const top=new THREE.Mesh(new THREE.CylinderGeometry(.066,.071,.010,40),K.flat('#393d44'));
    top.position.y=.066; pivot.add(top);
    sticks.push({name,pivot,mat,top,press:0});
  }
  // Small connection indicator: a subtle dot rather than a row of decorative lights.
  oval(group,0,.059,-.224,.008,.004,.008,K.flat('#a3bda0'));
  const left=new Set(['L','ZL','GL','L3','Up','Down','Left','Right','-','Capture']);
  const pawPulse=[0,0], axes=[0,0,0,0], pawPress=[0,0];
  const scheduler=window.DeskCatNintendo.createPawScheduler();
  let plans=[], wasVisible=false;
  const contact = new THREE.Vector3(), neighbor = new THREE.Vector3(), center = new THREE.Vector3();
  const topNormal=new THREE.Vector3(0,1,0);
  function active(name,s) { return s.buttons.has(name)||(pulses.get(name)||0)>0; }
  K.nintendoProp={
    group,
    update(dt,visible) {
      group.visible=visible;
      const api=window.DeskCatNintendo,s=api.state;
      if(!visible) {
        if(wasVisible) scheduler.reset();
        wasVisible=false;plans=[];pulses.clear();pawPulse.fill(0);axes.fill(0);pawPress.fill(0);
        api.drainEdges();return;
      }
      wasVisible=true;
      // Pose choice alone changes placement; controller input never moves the shell.
      group.position.copy(s.pose==='grip'?gripHome:floatHome);
      const edges=api.drainEdges();
      const t=performance.now()/1000;
      plans=scheduler.step(t,dt,s.buttons,s.axes,edges);
      for(const e of edges) if(e.down) {
        const i=left.has(e.name)?0:1,rate=plans[i].rate;
        const span=rate>=16? .030:rate>=8? .045:.075;
        pulses.set(e.name,span); pawPulse[i]=span;
      }
      for(const [n,v] of pulses) { if(v<=dt)pulses.delete(n);else pulses.set(n,v-dt); }
      for(let i=0;i<4;i++) {
        const target=Number.isFinite(s.axes[i])?Math.max(-1,Math.min(1,s.axes[i])):0;
        axes[i]+=(target-axes[i])*approach(16,dt);
      }
      for(let i=0;i<2;i++) {
        pawPulse[i]=Math.max(0,pawPulse[i]-dt);
        const down=[...s.buttons].some(n=>left.has(n)===(i===0));
        pawPress[i]+=((down||pawPulse[i]>0?1:0)-pawPress[i])*approach(18,dt);
      }
      // No group rotation or translation from input. Only the relevant cap/stick moves.
      for(const [n,b] of buttons) {
        const on=active(n,s);
        b.depth+=((on?1:0)-b.depth)*approach(32,dt);
        b.holder.position.y=b.y-.009*b.depth;
        b.side.color.copy(dark).lerp(b.shoulder?shoulderLit:lit,b.depth);
        if(b.normal) {
          if(b.on!==on) { b.top.map=on?b.pressed:b.normal; b.on=on; }
        } else b.top.color.copy(b.side.color);
      }
      sticks.forEach((b,i)=>{
        b.pivot.rotation.z+=(-axes[i*2]*.35-b.pivot.rotation.z)*approach(18,dt);
        b.pivot.rotation.x+=(-axes[i*2+1]*.35-b.pivot.rotation.x)*approach(18,dt);
        b.press+=((active(b.name,s)?1:0)-b.press)*approach(32,dt);
        b.pivot.position.y=.072-.009*b.press;
        b.mat.color.copy(dark).lerp(lit,b.press);
        b.top.material.color.set('#393d44').lerp(lit,b.press);
      });
      group.updateMatrixWorld(true);
      topNormal.set(0,1,0).transformDirection(group.matrixWorld);
    },
    // Read real mesh coordinates after animation; geometry and labels never move independently.
    buttonTop(name,out) {
      const b=buttons.get(name);
      if(b) {
        if(name==='GL'||name==='GR') {
          // The hidden rear switch is represented by a wrap around the visible outer edge.
          // Stay outside the handle envelope, rather than sending the paw through its mesh.
          const side=name==='GL'?-1:1;
          return out.set(side*.657,.055,.26).applyMatrix4(group.matrixWorld);
        }
        if(name==='ZL'||name==='ZR') {
          // The lower trigger is approached from its exposed leading edge.
          return out.set(0,.047,-.079).applyMatrix4(b.holder.matrixWorld);
        }
        if(name==='L'||name==='R') return out.set(0,.042,-.035).applyMatrix4(b.holder.matrixWorld);
        return out.set(0,b.contactY,0).applyMatrix4(b.holder.matrixWorld);
      }
      const stick=sticks.find(b=>b.name===name);
      return stick?out.set(0,.073,0).applyMatrix4(stick.pivot.matrixWorld):null;
    },
    // Return a world-space paw center and a responsive spring speed.
    pawTarget(side,out) {
      const i=side>0?0:1,plan=plans[i];
      if(window.DeskCatNintendo.state.pose==='grip') {
        this.grip(side,out);
        return 6;
      }
      if(!plan?.target||!this.buttonTop(plan.target,contact)) {
        // Tuck the idle paw beside the chest, behind the controller rather than on its edge.
        // The idle paws sit below their shoulders, close to the chest.
        // Do not park them outside the shoulders or above the wrist line.
        out.set(group.position.x+side*.38,1.00,.57);
        return 5.5;
      }
      center.copy(contact);
      // Cover a pair of close controls, never average distant keys into empty space.
      // For more than two simultaneous presses use the latest primary plus nearest held cap.
      if(!plan.stick) {
        let best=.13,found=false;
        for(const n of plan.held) if(n!==plan.target&&this.buttonTop(n,neighbor)) {
          const d=contact.distanceTo(neighbor);
          if(d<best){best=d;center.copy(neighbor);found=true;}
        }
        if(found)center.lerp(contact,.5);
      }
      const fast=plan.rate>=16, rapid=plan.rate>=8;
      const rear=plan.target==='GL'||plan.target==='GR';
      const shoulder=['L','R','ZL','ZR'].includes(plan.target);
      const lift=plan.down?(fast? .064:.063):plan.stick? .065:rapid? .090:.125;
      // Keep the bean above the actual top surface, including the raised stick cap.
      const tap=plan.down&&plan.heldFor<.07&&rapid?(plan.phase? .006:0):0;
      out.copy(center).addScaledVector(topNormal,lift+tap);
      if(rear) out.x+=side*.015;
      if(shoulder) out.z+=.025;
      return fast?14:rapid?11:9;
    },
    pawIsActive(side) { return !!plans[side>0?0:1]?.target; },
    grip(side,out) {
      const localSide=-side,i=localSide<0?0:1;
      // Small filtered thumb movement and a gentle press; the grip stays on its own handle.
      return out.set(localSide*.51+axes[i*2]*.009,.014-.012*pawPress[i],.308-axes[i*2+1]*.009)
        .applyMatrix4(group.matrixWorld);
    }
  };
})();
