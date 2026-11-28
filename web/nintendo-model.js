// Original stylized Pro-style controller; local coordinates follow the player's view.
// Caps use opaque textures mapped onto their actual surfaces: no overlapping text planes.
'use strict';
(() => {
  const { approach } = K;
  const group = new THREE.Group();
  group.position.set(0.02, 0.72, 0.79);
  group.rotation.set(0.27, Math.PI, 0);
  group.scale.setScalar(0.87);
  group.visible = false;
  K.scene.add(group);
  const outline = new THREE.Shape();
  outline.moveTo(-.12,.205);
  outline.bezierCurveTo(-.23,.205,-.28,.237,-.39,.226);
  outline.bezierCurveTo(-.49,.217,-.535,.139,-.55,.032);
  outline.bezierCurveTo(-.575,-.116,-.61,-.267,-.542,-.351);
  outline.bezierCurveTo(-.483,-.424,-.384,-.399,-.33,-.304);
  outline.bezierCurveTo(-.29,-.234,-.26,-.166,-.18,-.132);
  outline.bezierCurveTo(-.085,-.10,.085,-.10,.18,-.132);
  outline.bezierCurveTo(.26,-.166,.29,-.234,.33,-.304);
  outline.bezierCurveTo(.384,-.399,.483,-.424,.542,-.351);
  outline.bezierCurveTo(.61,-.267,.575,-.116,.55,.032);
  outline.bezierCurveTo(.535,.139,.49,.217,.39,.226);
  outline.bezierCurveTo(.28,.237,.23,.205,.12,.205);
  outline.quadraticCurveTo(0,.19,-.12,.205);
  outline.closePath();
  function shell(y,depth,bevel,top,side,scale=1) {
    const g = new THREE.ExtrudeGeometry(outline,{depth,bevelEnabled:true,bevelThickness:bevel,bevelSize:bevel,bevelSegments:4,curveSegments:24,steps:1});
    g.rotateX(-Math.PI/2);
    const mesh = new THREE.Mesh(g,[K.flat(top),K.flat(side)]);
    mesh.scale.set(scale,1,scale); mesh.position.y=y; group.add(mesh);
  }
  shell(-.080,.045,.014,'#33363d','#292c32',1.018);
  shell(-.035,.080,.021,'#555962','#41454e');
  // Fine contour along the face, rather than a thick pale strip below the shell.
  const contour = outline.getPoints(96).map(p=>new THREE.Vector3(p.x,.068,-p.y));
  group.add(new THREE.LineLoop(new THREE.BufferGeometry().setFromPoints(contour),
    new THREE.LineBasicMaterial({color:'#8c9097'})));

  const buttons = new Map(), pulses = new Map();
  const dark = new THREE.Color('#24272d'), lit = new THREE.Color('#739b72');
  const sphere = new THREE.SphereGeometry(1,24,16);
  function oval(parent,x,y,z,sx,sy,sz,material) {
    const mesh=new THREE.Mesh(sphere,material); mesh.position.set(x,y,z);
    mesh.scale.set(sx,sy,sz); parent.add(mesh); return mesh;
  }
  function capTexture(mark,pressed) {
    const canvas=document.createElement('canvas'); canvas.width=128; canvas.height=128;
    const ctx=canvas.getContext('2d');
    ctx.fillStyle=pressed?'#739b72':'#24272d'; ctx.fillRect(0,0,128,128);
    ctx.fillStyle='#f0f0ee'; ctx.font='600 68px sans-serif';
    ctx.textAlign='center'; ctx.textBaseline='middle';
    ctx.fillText(mark,64,65,106);
    const tex=new THREE.CanvasTexture(canvas);
    tex.minFilter=THREE.LinearMipmapLinearFilter;
    tex.magFilter=THREE.LinearFilter;
    tex.anisotropy=Math.min(4,K.renderer.capabilities.getMaxAnisotropy());
    return tex;
  }
  // Set cap UVs in controller-local player orientation. Keep glyphs on the cap itself.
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
    buttons.set(name,{holder,side,top,normal,pressed,y,depth:0,on:false});
  }
  // Asymmetric layout, with compact face buttons and a single connected cross.
  for(const [n,x,z] of [['X',.33,-.153],['A',.407,-.076],['B',.33,.001],['Y',.253,-.076]])
    button(n,x,.087,z,.035,n);
  const cross=new THREE.Mesh(new THREE.BoxGeometry(.052,.024,.052),K.flat('#24272d'));
  cross.position.set(-.22,.086,.071); group.add(cross);
  for(const [n,x,z,mark] of [['Up',-.22,.019,'▲'],['Right',-.168,.071,'▶'],['Down',-.22,.123,'▼'],['Left',-.272,.071,'◀']])
    button(n,x,.086,z,.026,mark,true);
  button('-',-.112,.085,-.136,.023,'−'); button('+',.112,.085,-.136,.023,'+');
  button('Capture',-.077,.085,.010,.021,'□'); button('Home',.077,.085,.010,.021,'⌂');
  button('C',.077,.085,.071,.021,'C');
  // Shoulder/trigger and rear controls have no face glyphs showing through the housing.
  for(const [name,x,y,z,r] of [['L',-.37,.049,-.221,.045],['R',.37,.049,-.221,.045],
    ['ZL',-.42,-.013,-.224,.046],['ZR',.42,-.013,-.224,.046],
    ['GL',-.44,-.096,.195,.043],['GR',.44,-.096,.195,.043]]) button(name,x,y,z,r);
  const sticks=[];
  for(const [name,x,z] of [['L3',-.34,-.122],['R3',.24,.108]]) {
    oval(group,x,.072,z,.078,.019,.078,K.flat('#92969f'));
    oval(group,x,.082,z,.064,.013,.064,K.flat('#292c32'));
    const pivot=new THREE.Group(); pivot.position.set(x,.087,z); group.add(pivot);
    const mat=K.flat('#24272d');
    const shaft=new THREE.Mesh(new THREE.CylinderGeometry(.024,.029,.053,20),K.flat('#25282e'));
    shaft.position.y=.024; pivot.add(shaft);
    oval(pivot,0,.048,0,.060,.023,.060,mat);
    const top=new THREE.Mesh(new THREE.CylinderGeometry(.046,.051,.009,32),K.flat('#393d44'));
    top.position.y=.066; pivot.add(top);
    sticks.push({name,pivot,mat,top,press:0});
  }
  // Small connection indicator: a subtle dot rather than a row of decorative lights.
  oval(group,0,.072,-.165,.012,.005,.012,K.flat('#a3bda0'));
  const left=new Set(['L','ZL','GL','L3','Up','Down','Left','Right','-','Capture']);
  const pawPulse=[0,0], axes=[0,0,0,0], pawPress=[0,0];
  function active(name,s) { return s.buttons.has(name)||(pulses.get(name)||0)>0; }
  K.nintendoProp={
    group,
    update(dt,visible) {
      group.visible=visible;
      const api=window.KeyCatNintendo,s=api.state;
      if(!visible) { pulses.clear(); pawPulse.fill(0); axes.fill(0); pawPress.fill(0); api.drainEdges(); return; }
      for(const e of api.drainEdges()) if(e.down) {
        pulses.set(e.name,.13); pawPulse[left.has(e.name)?0:1]=.13;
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
        b.side.color.copy(dark).lerp(lit,b.depth);
        if(b.normal) {
          if(b.on!==on) { b.top.map=on?b.pressed:b.normal; b.on=on; }
        } else b.top.color.copy(b.side.color);
      }
      sticks.forEach((b,i)=>{
        b.pivot.rotation.z+=(-axes[i*2]*.35-b.pivot.rotation.z)*approach(18,dt);
        b.pivot.rotation.x+=(-axes[i*2+1]*.35-b.pivot.rotation.x)*approach(18,dt);
        b.press+=((active(b.name,s)?1:0)-b.press)*approach(32,dt);
        b.pivot.position.y=.087-.009*b.press;
        b.mat.color.copy(dark).lerp(lit,b.press);
        b.top.material.color.set('#393d44').lerp(lit,b.press);
      });
      group.updateMatrixWorld(true);
    },
    grip(side,out) {
      const localSide=-side,i=localSide<0?0:1;
      // Small filtered thumb movement and a gentle press; the grip stays on its own handle.
      return out.set(localSide*.53+axes[i*2]*.009,.012-.012*pawPress[i],.225-axes[i*2+1]*.009)
        .applyMatrix4(group.matrixWorld);
    }
  };
})();
