// Independent state adapter. Include in the existing page before subscribing.
(() => {
  const state = { connected: false, gameMode: false, pose: 'float', buttons: new Set(), axes: [0,0,0,0], raw: [2048,2048,2048,2048], edges: [] };
  window.addEventListener('keycat-controller', ({ detail: e }) => {
    if (!e) return;
    switch(e.kind) {
      case 'connected': state.connected = true; break;
      case 'disconnected': state.connected = false; state.buttons.clear(); state.axes = [0,0,0,0]; state.edges.length = 0; break;
      case 'snapshot': state.buttons = new Set(e.buttons); break;
      case 'button':
        if (e.down) state.buttons.add(e.name); else state.buttons.delete(e.name);
        if (state.gameMode) {
          state.edges.push({name:e.name, down:e.down, at:performance.now()/1000});
          if (state.edges.length > 128) state.edges.splice(0, state.edges.length - 128);
        }
        break;
      case 'sticks': state.axes = e.axes.slice(); state.raw = e.raw.slice(); break;
      case 'pose': state.pose = e.value === 'grip' ? 'grip' : 'float'; break;
      case 'gameMode': state.gameMode = !!e.active; if (!state.gameMode) state.edges.length = 0; break;
    }
  });
  function createPawScheduler() {
  const left = new Set(['L','ZL','GL','L3','Up','Down','Left','Right','-','Capture']);
  const names = ['B','A','Y','X','R','ZR','+','R3','Down','Right','Left','Up','L','ZL','-','L3','Home','Capture','GR','GL','C'];
  const index = n => left.has(n)?0:1;
  const records = new Map();
  const hands = [0,1].map(()=>({recent:[],target:null,lastActivity:-Infinity,stick:false,phase:0}));
  const pulses = new Map();
  const duration = rate => rate>=16? .030:rate>=8? .045:.075;
  function reset() {
    records.clear();pulses.clear();
    for(const h of hands){h.recent=[];h.target=null;h.lastActivity=-Infinity;h.stick=false;h.phase=0;}
  }
  function step(t,dt,buttons,axes,edges) {
    for(const h of hands) h.recent=h.recent.filter(v=>t-v<0.5);
    for(const e of edges) {
      if(!names.includes(e.name))continue;
      const h=hands[index(e.name)],at=Number.isFinite(e.at)?Math.min(t,e.at):t;
      let r=records.get(e.name);
      if(e.down){
        if(r?.held)continue;
        h.recent.push(at);h.lastActivity=t;
        r={held:true,downAt:at,lastDown:at,releaseAt:null};
        records.set(e.name,r);
        pulses.set(e.name,t+duration(h.recent.length*2));
        h.target=e.name;h.phase=(h.phase+1)%2;
      } else if(r?.held){
        r.held=false;r.releaseAt=at;h.lastActivity=t;
      }
    }
    // Snapshots after attach, page reload, or a bounded edge queue reconcile held state.
    for(const name of names){
      const held=buttons.has(name),r=records.get(name);
      if(held&&!r?.held) {
        records.set(name,{held:true,downAt:t,lastDown:t,releaseAt:null});
        const h=hands[index(name)];h.lastActivity=t;if(!h.target)h.target=name;
      } else if(!held&&r?.held){r.held=false;r.releaseAt=t;}
    }
    for(const [n,until] of pulses)if(until<=t)pulses.delete(n);
    const result=hands.map((h,i)=>{
      const held=names.filter(n=>index(n)===i&&buttons.has(n));
      const pressed=names.filter(n=>index(n)===i&&(buttons.has(n)||pulses.has(n)));
      const newest=arr=>arr.reduce((a,n)=>!a||(records.get(n)?.lastDown??-Infinity)>=(records.get(a)?.lastDown??-Infinity)?n:a,null);
      const rate=h.recent.length*2;
      // Stick activity uses hysteresis, including a deflected stick held still.
      const mag=Math.hypot(axes[i*2]||0,axes[i*2+1]||0);
      h.stick=mag>(h.stick? .045:.085);
      if(h.stick)h.lastActivity=t;
      const stickName=i===0?'L3':'R3';
      // When steering and holding a shoulder button, keep the paw on the stick.
      const shoulder=new Set(i===0?['L','ZL','GL']:['R','ZR','GR']);
      const primary=h.stick&&pressed.every(n=>shoulder.has(n)||n===stickName)?stickName:newest(pressed);
      if(primary){h.target=primary;h.lastActivity=t;}
      else if(h.stick){h.target=stickName;}
      else if(t-h.lastActivity>.15)h.target=null;
      const target=h.target;
      const down=!!target&&(buttons.has(target)||pulses.has(target));
      return {target,down,held,pressed,rate,phase:h.phase,stick:h.stick&&target===stickName,
        heldFor:target&&buttons.has(target)?Math.max(0,t-(records.get(target)?.downAt??t)):0};
    });
    return result;
  }
  return {reset,step};
}
  window.KeyCatNintendo = {
    createPawScheduler,
    state,
    drainEdges: () => state.edges.splice(0),
    // Renderer should hide keyboard/mouse/trackpad meshes only, not native listeners.
    get showController() { return state.connected && state.gameMode; }
  };
})();
