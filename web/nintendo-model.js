// Stylized Switch 2 Pro-style controller. Original geometry; no external assets.
'use strict';
(() => {
  const { V, approach } = K;
  const group = new THREE.Group();
  group.position.set(0.02, 0.50, 0.72);
  group.rotation.x = 0.20;
  group.visible = false;
  K.scene.add(group);
  const sphere = new THREE.SphereGeometry(1, 24, 16);
  const shell = K.flat('#31343b'), edge = K.flat('#16191e'), panel = K.flat('#484d55');
  function oval(parent, x,y,z, sx,sy,sz, mat, tilt=0) {
    const mesh = new THREE.Mesh(sphere, mat);
    mesh.position.set(x,y,z); mesh.scale.set(sx,sy,sz); mesh.rotation.y = tilt;
    parent.add(mesh); return mesh;
  }
  oval(group,0,0,0,.53,.105,.245,edge);
  oval(group,0,.027,0,.50,.09,.224,shell);
  for (const side of [-1,1]) {
    oval(group,side*.405,-.028,.13,.19,.115,.32,edge,side*-.36);
    oval(group,side*.405,-.008,.12,.17,.10,.29,shell,side*-.36);
  }
  oval(group,0,.077,-.012,.34,.04,.185,panel);
  const buttons = new Map(), pulses = new Map();
  const baseColor = new THREE.Color('#171a20'), pressColor = new THREE.Color('#a5d68a');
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
    const mat=K.flat('#171a20');
    const mesh=new THREE.Mesh(new THREE.CylinderGeometry(r,r,.023,20),mat);
    holder.add(mesh); if(mark) label(holder,mark,.0125,r*1.65);
    buttons.set(name,{holder,mat,y,depth:0}); return holder;
  }
  for(const [n,x,z] of [['X',.32,-.135],['A',.408,-.052],['B',.32,.031],['Y',.232,-.052]]) button(n,x,.119,z);
  for(const [n,x,z,mark] of [['Up',-.22,.01,'▲'],['Right',-.156,.074,'▶'],['Down',-.22,.138,'▼'],['Left',-.284,.074,'◀']]) button(n,x,.119,z,.034,mark);
  button('-',-.11,.124,-.126,.027,'−'); button('+',.11,.124,-.126,.027,'+');
  button('Capture',-.084,.124,.025,.026,'□'); button('Home',.084,.124,.025,.026,'⌂'); button('C',.084,.124,.108,.026,'C');
  for (const [name,x,z,y] of [['L',-.37,-.20,.068],['R',.37,-.20,.068],['ZL',-.46,-.20,.013],['ZR',.46,-.20,.013],['GL',-.43,.20,-.055],['GR',.43,.20,-.055]]) button(name,x,y,z,.047,name);
  const sticks=[];
  for(const [name,x,z] of [['L3',-.32,-.12],['R3',.24,.125]]) {
    oval(group,x,.107,z,.083,.025,.083,edge);
    const pivot=new THREE.Group(); pivot.position.set(x,.114,z); group.add(pivot);
    const mat=K.flat('#171a20');
    const shaft=new THREE.Mesh(new THREE.CylinderGeometry(.025,.03,.061,16),edge); shaft.position.y=.027; pivot.add(shaft);
    oval(pivot,0,.058,0,.064,.024,.064,mat);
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
        b.pivot.position.y=.114-.012*b.press;
        b.mat.color.copy(baseColor).lerp(pressColor,b.press);
      });
      group.updateMatrixWorld(true);
    },
    grip(side,out) {
      const i=side<0?0:1,s=window.KeyCatNintendo.state,a=s.axes;
      const down=[...s.buttons].some(n=>left.has(n)===(i===0));
      const tap=down || pawPulse[i]>0;
      return out.set(side*.46+a[i*2]*.024,.055-(tap ? .027 : 0),.19-a[i*2+1]*.022).applyMatrix4(group.matrixWorld);
    }
  };
})();
