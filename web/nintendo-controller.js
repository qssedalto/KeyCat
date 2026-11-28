// Independent state adapter. Include in the existing page before subscribing.
(() => {
  const state = { connected: false, gameMode: false, buttons: new Set(), axes: [0,0,0,0], raw: [2048,2048,2048,2048], edges: [] };
  window.addEventListener('keycat-controller', ({ detail: e }) => {
    if (!e) return;
    switch(e.kind) {
      case 'connected': state.connected = true; break;
      case 'disconnected': state.connected = false; state.buttons.clear(); state.axes = [0,0,0,0]; state.edges.length = 0; break;
      case 'snapshot': state.buttons = new Set(e.buttons); break;
      case 'button':
        if (e.down) state.buttons.add(e.name); else state.buttons.delete(e.name);
        if (state.gameMode) {
          state.edges.push({name:e.name, down:e.down});
          if (state.edges.length > 128) state.edges.splice(0, state.edges.length - 128);
        }
        break;
      case 'sticks': state.axes = e.axes.slice(); state.raw = e.raw.slice(); break;
      case 'gameMode': state.gameMode = !!e.active; if (!state.gameMode) state.edges.length = 0; break;
    }
  });
  window.KeyCatNintendo = {
    state,
    drainEdges: () => state.edges.splice(0),
    // Renderer should hide keyboard/mouse/trackpad meshes only, not native listeners.
    get showController() { return state.connected && state.gameMode; }
  };
})();
