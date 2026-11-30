'use strict';

let archiveClipboard = null;
let archiveBackup = null;
let clipSearch = '';
let clipFilter = 'all';
const archivePages = ['achievements', 'clipboard', 'backup'];

function archiveSend(action, extra = {}) {
  send({ archive: { action, ...extra } });
}
function archiveButton(label, action, extra = {}, disabled = false) {
  const b = el('button', label);
  b.disabled = disabled;
  b.onclick = () => archiveSend(action, extra);
  return b;
}
function archiveToggle(label, checked, action, extra = {}, disabled = false) {
  const wrap = el('label', undefined, 'archive-setting');
  const box = el('input'); box.type = 'checkbox'; box.checked = Boolean(checked);
  box.disabled = disabled;
  box.onchange = () => archiveSend(action, { ...extra, enabled: box.checked });
  wrap.append(box, el('span', label)); return wrap;
}
function archiveNotice(text) { $stats('statisticsNotice').textContent = text || ''; }
function archiveRoot() { const root = $stats('inputDashboard'); root.replaceChildren(); return root; }
function requestArchivePage(page) {
  if (page === 'achievements') {
    renderAchievements();
    send({ refresh: true });
  } else if (page === 'clipboard') {
    archiveNotice('正在读取本地剪贴板历史…');
    archiveSend('clipboardStatus');
  } else if (page === 'backup') {
    archiveNotice('正在读取备份设置…');
    archiveSend('backupStatus');
  }
}

const previousInitStats = window.initStats;
window.initStats = mem => {
  previousInitStats(mem);
  if (inputPage === 'achievements') renderAchievements();
};

function renderAchievements() {
  const root = archiveRoot();
  if (!data) { root.append(card('正在读取小猫记忆…')); return; }
  const days = Object.values(data.days || {});
  const n = (d, k) => Math.max(0, Number(d[k]) || 0);
  const total = k => days.reduce((sum, d) => sum + n(d, k), 0);
  const fish = typeof dailyRewardRows === 'function' ? dailyRewardRows().reduce((sum,d)=>sum+d.fish_count,0) : days.reduce((sum, d) => sum + Math.floor(n(d, 'keys') / 300), 0);
  const active = days.filter(d => ['keys','pets','petSec','pushes','breaks','focus','blinks'].some(k => n(d,k) > 0)).length;
  const together = summary(data).together;
  const bond = Math.max(0, Number(data.bond) || 0);
  const metrics = [
    ['累计按键', total('keys')], ['累计小鱼干', fish],
    ['相识天数', together], ['有互动的日数', active],
    ['累计抚摸', total('pets')], ['累计打盹（分钟）', Math.floor(total('napSec') / 60)],
    ['累计番茄钟', total('focus')], ['累计慢眨眼', total('blinks')]
  ];
  const overview = card('我们的长期记忆');
  const grid = el('div', undefined, 'metric-grid');
  for (const [label, value] of metrics) {
    const item = el('div');
    item.append(el('div', label, 'hint'), el('div', Math.floor(value).toLocaleString(), 'metric-value'));
    grid.append(item);
  }
  overview.append(grid); root.append(overview);
  const milestones = [
    ['初次相遇', '陪伴 1 天', together, 1], ['一周伙伴', '陪伴 7 天', together, 7],
    ['一个月的陪伴', '陪伴 30 天', together, 30], ['百日纪念', '陪伴 100 天', together, 100],
    ['周年纪念', '陪伴 365 天', together, 365], ['小鱼干开张', '累计获得 1 条小鱼干', fish, 1],
    ['鱼干收藏家', '累计获得 100 条小鱼干', fish, 100], ['鱼干大户', '累计获得 1000 条小鱼干', fish, 1000],
    ['勤奋爪爪', '累计按键 10000 次', total('keys'), 10000], ['键盘大师', '累计按键 100000 次', total('keys'), 100000],
    ['摸摸头', '抚摸 100 次', total('pets'), 100], ['贴心伙伴', '抚摸 1000 次', total('pets'), 1000],
    ['慢眨眼', '互相慢眨眼 10 次', total('blinks'), 10], ['一起专注', '完成 10 个番茄钟', total('focus'), 10],
    ['甜蜜午睡', '累计打盹 10 小时', total('napSec') / 3600, 10], ['成为家人', '亲密度达到 300', bond, 300]
  ];
  const count = milestones.filter(m => m[2] >= m[3]).length;
  const group = card(`成就 · ${count} / ${milestones.length}`);
  for (const [title, description, value, target] of milestones) {
    const item = el('div', undefined, 'archive-milestone');
    const header = el('div', undefined, 'archive-header');
    header.append(el('b', title), el('span', value >= target ? '已解锁' : `${Math.floor(value).toLocaleString()} / ${target.toLocaleString()}`, 'hint'));
    const meter = el('div', undefined, 'meter'); const fill = el('div');
    fill.style.width = `${Math.min(100, value / target * 100)}%`; meter.append(fill);
    item.append(header, meter, el('div', description, 'hint')); group.append(item);
  }
  root.append(group);
  archiveNotice('长期统计基于仍然保留的原版猫咪记忆。旧版本已删除的日记录无法补回；相识天数是日历时间，不代表持续使用时长。成就按累计值判定，不伪造解锁日期。');
}

function renderClipboard(state) {
  const root = archiveRoot();
  const settings = card('剪贴板历史 · 本机保存');
  settings.append(archiveToggle('启用剪贴板历史', state.enabled, 'clipboardEnabled'));
  settings.append(archiveToggle('保存纯文本（上限 20 MB）', state.types?.text, 'clipboardType', {kind:'text'}, !state.enabled));
  settings.append(archiveToggle('保存文件及文件夹（完整原件）', state.types?.files, 'clipboardType', {kind:'files'}, !state.enabled));
  settings.append(archiveToggle('保存图片原始表示（上限 50 MB）', state.types?.image, 'clipboardType', {kind:'image'}, !state.enabled));
  settings.append(el('div', '', 'archive-note'));
  const actions = el('div', undefined, 'archive-actions');
  actions.append(archiveButton('删除未收藏', 'clear'), archiveButton('删除全部', 'clearAll'));
  settings.append(actions); root.append(settings);
  const list = card('本地历史与收藏');
  const filter = el('div', undefined, 'archive-actions');
  const search = el('input', undefined, 'archive-search'); search.type = 'search'; search.placeholder = '搜索历史预览'; search.value = clipSearch;
  const type = el('select');
  for (const [v,l] of [['all','全部'],['favorite','收藏'],['text','文字'],['files','文件'],['image','图片']]) {
    const opt = el('option',l); opt.value = v; type.append(opt);
  }
  type.value = clipFilter;
  const results = el('div');
  function renderRows() {
    results.replaceChildren();
    const query = clipSearch.toLocaleLowerCase();
    const items = (state.rows || []).filter(r => (clipFilter === 'all' || (clipFilter === 'favorite' ? r.favorite : r.kind === clipFilter)) && String(r.preview).toLocaleLowerCase().includes(query));
    for (const row of items) {
      const item = el('div', undefined, 'archive-milestone');
      const header = el('div', undefined, 'archive-header');
      const label = row.kind === 'files' ? (row.fileArchivePartial ? '部分文件原件' : (row.fileArchived ? '文件原件' : '文件路径（未归档）')) : (({text:'文字',image:'图片'})[row.kind] || row.kind);
      header.append(el('b', (row.favorite ? '★ ' : '') + label), el('span', formatExactTime(row.time), 'hint'));
      const buttons = el('div', undefined, 'archive-actions');
      buttons.append(archiveButton('再次复制', 'recopy', {id:row.id}), archiveButton(row.favorite ? '取消收藏' : '收藏', 'favorite', {id:row.id}), archiveButton('删除', 'delete', {id:row.id}));
      item.append(header, el('div', row.preview, 'archive-preview'), el('div', `${(Number(row.bytes || 0) / 1024).toFixed(1)} KB`, 'hint'), buttons);
      results.append(item);
    }
    if (!items.length) results.append(el('p', '没有符合条件的记录', 'hint'));
  }
  search.oninput = () => { clipSearch = search.value; renderRows(); };
  type.onchange = () => { clipFilter = type.value; renderRows(); };
  filter.append(search,type); list.append(filter,results); root.append(list); renderRows();
  archiveNotice(
    state.message && state.message !== '已保存到本地历史'
      ? state.message : ''
  );
}

function renderBackup(state) {
  const root = archiveRoot();
  const dest = card('本地文件夹 / iCloud 云盘');
  dest.append(el('div', state.folder || '尚未选择备份文件夹', 'archive-path'));
  const group = el('div', undefined, 'archive-actions');
  group.append(archiveButton(state.folder ? '更改文件夹' : '选择文件夹', 'chooseFolder', {}, state.busy), archiveButton('立即备份', 'backupNow', {}, state.busy || !state.folder));
  dest.append(group, archiveToggle('每小时自动备份（应用运行期间）', state.automatic, 'autoBackup', {}, state.busy || !state.folder));
  dest.append(el('div', state.lastBackup ? '上次快照：' + new Date(state.lastBackup * 1000).toLocaleString() : '尚未创建成功快照', 'hint'));
  dest.append(el('p', '每台安装使用独立 UUID 子目录。只备份统计与小猫记忆，不备份剪贴板历史。选择 iCloud 云盘时由 macOS 负责上传；DeskCat 不直接连接云服务。', 'archive-note'));
  root.append(dest);
  const tools = card('数据库管理');
  const buttons = el('div', undefined, 'archive-actions');
  for (const [label, action] of [['导出全部 CSV','csv'],['检查完整性','integrity'],['合并恢复备份','restore'],['在访达显示统计数据库','reveal']])
    buttons.append(archiveButton(label, action, {}, state.busy));
  tools.append(buttons, el('p','恢复使用非破坏性合并：旧分钟记录和新毫秒事件分别处理；相同来源标识、时间和分类取较大值。小猫每日记忆仍按快照合并。', 'archive-note'));
  root.append(tools);
  archiveNotice(state.message || '自动备份默认关闭。');
}
window.initArchive = state => {
  if (!state || state.page !== inputPage) return;
  if (state.page === 'clipboard') { archiveClipboard = state; renderClipboard(state); }
  else if (state.page === 'backup') { archiveBackup = state; renderBackup(state); }
};
