'use strict';

let inputData = null;
let inputPage = 'today';
let trendMetric = 'keyboard';

const categoryLabels = {
  keyboard: '键盘按键',
  modifier: '修饰键',
  key_repeat: '自动重复',
  shortcut: '组合快捷键',
  mouse_click: '鼠标点击',
  mouse_scroll: '鼠标滚动',
  trackpad_click: '妙控板点按',
  trackpad_contact: '单指接触周期',
  trackpad_gesture: '妙控板手势',
  clipboard_copy: '复制操作',
  clipboard_paste: '粘贴请求'
};

const nameLabels = {
  'Ordinary key': '普通按键',
  'Other': '其他',
  'Left button': '鼠标左键',
  'Right button': '鼠标右键',
  'Middle button': '鼠标中键',
  'Forward': '前进键',
  'Back': '后退键',
  'Thumb button': '拇指按键',
  'Top button': '顶部按键',
  'Horizontal': '横向滚动',
  'Vertical': '纵向滚动',
  'Tap': '点按',
  'Secondary click': '辅助点按',
  'Single finger session': '单指接触',
  'Two-finger scroll': '双指滚动',
  'Pinch': '捏合缩放',
  'Rotate': '旋转',
  'Smart zoom': '智能缩放',
  'Three-finger swipe': '三指滑动',
  'Four-finger swipe': '四指滑动',
  'Five-finger swipe': '五指滑动',
  'Swipe': '滑动',
  files: '文件',
  image: '图片',
  text: '文字',
  other: '其他格式',
  'Paste request': '粘贴请求'
};

const metricGroups = [
  ['keyboard', '键盘按键', ['keyboard', 'modifier']],
  ['mouse', '鼠标操作', ['mouse_click', 'mouse_scroll']],
  ['trackpad', '妙控板操作', ['trackpad_gesture','trackpad_click','trackpad_contact']],
  ['clipboard', '剪贴板操作', ['clipboard_copy', 'clipboard_paste']],
  ['shortcut', '快捷键', ['shortcut']],
  ['repeat', '重复按键', ['key_repeat']],
  ['cat', '猫咪互动', ['cat_event']]
];

const $stats = id => document.getElementById(id);

function el(tag, text, cls) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (cls) node.className = cls;
  return node;
}

function card(title) {
  const node = el('div', undefined, 'card');
  if (title) node.append(el('h2', title));
  return node;
}

function sum(categories) {
  return (inputData?.summary || [])
    .filter(row => categories.includes(row.category))
    .reduce((n, row) => n + Number(row.count), 0);
}

function queryRange() {
  if (inputPage === 'today') return 'today';

  const range = $stats('statsRange').value;

  if (range !== 'custom') return range;

  const start = $stats('rangeStart').value;
  const end = $stats('rangeEnd').value;

  if (!start || !end || start > end) return null;

  return `custom|${start}|${end}`;
}

function requestStats() {
  if (['achievements', 'clipboard', 'backup'].includes(inputPage)) {
    requestArchivePage(inputPage);
    return;
  }
  const range = queryRange();

  if (!range) return;

  $stats('statisticsNotice').textContent = '正在读取统计…';

  send({ queryInputStats: range });
}

function switchPage(page) {
  inputPage = page;

  $stats('legacyToday').hidden = page !== 'today';
  $stats('rangeControls').hidden =
    !['history', 'input'].includes(page);

  $stats('save').disabled = !['today', 'history', 'input'].includes(page);

  for (const b of $stats('statsTabs').querySelectorAll('button')) {
    b.classList.toggle('selected', b.dataset.page === page);
  }

  inputData = null;
  $stats('inputDashboard').replaceChildren();
  requestStats();
}

function showMetrics(parent) {
  const node = card('输入统计');
  const grid = el('div', undefined, 'metric-grid');

  for (const [, label, categories] of metricGroups) {
    const item = el('div');

    item.append(
      el('div', label, 'hint'),
      el('div', sum(categories).toLocaleString(), 'metric-value')
    );

    grid.append(item);
  }

  node.append(grid);
  parent.append(node);
}

function trendRows() {
  const group = metricGroups.find(x => x[0] === trendMetric);
  const buckets = new Map();

  for (const row of inputData?.trend || []) {
    if (!group[2].includes(row.category)) continue;

    buckets.set(
      row.period,
      (buckets.get(row.period) || 0) + Number(row.count)
    );
  }

  return [...buckets.entries()]
    .sort((a, b) => a[0].localeCompare(b[0]));
}

function showTrend(parent) {
  const node = card('活跃趋势');

  const select = el('select');

  for (const [value, label] of metricGroups) {
    const option = el('option', label);
    option.value = value;
    select.append(option);
  }

  select.value = trendMetric;
  select.onchange = () => {
    trendMetric = select.value;
    renderInputStats();
  };

  node.append(select);

  const scroll = el('div', undefined, 'trend-scroll');
  const chart = el('div', undefined, 'trend-chart');
  const rows = trendRows();

  const max = Math.max(1, ...rows.map(row => row[1]));

  for (const [period, count] of rows) {
    const col = el('div', undefined, 'trend-column');
    const bar = el('div', undefined, 'stick');

    bar.style.height = `${Math.max(2, count / max * 120)}px`;

    col.title = `${period}：${count.toLocaleString()} 次`;

    col.append(
      el('div', count.toLocaleString(), 'value'),
      bar,
      el('div', period.length === 10 ? period.slice(5) : period)
    );

    chart.append(col);
  }

  if (!rows.length) {
    node.append(el('p', '该时间范围暂无统计记录', 'hint'));
  } else {
    scroll.append(chart);
    node.append(scroll);
  }

  node.append(el(
    'div',
    '仅显示有统计记录的时间区间。',
    'hint'
  ));

  parent.append(node);
}


function displayInputName(row) {
  if (row.category !== 'shortcut') {
    return nameLabels[row.name] || row.name;
  }

  const symbols = {
    Cmd: '⌘',
    Ctrl: '⌃',
    Opt: '⌥',
    Shift: '⇧',
    Fn: 'Fn '
  };

  const specialKeys = {
    Return: '↩',
    Backspace: '⌫',
    'Forward Delete': '⌦',
    Escape: '⎋',
    Tab: '⇥',
    Left: '←',
    Right: '→',
    Up: '↑',
    Down: '↓',
    Space: 'Space'
  };

  let name = String(row.name);
  let prefix = '';

  while (/^(Cmd|Ctrl|Opt|Shift|Fn)\+/.test(name)) {
    const match =
      name.match(/^(Cmd|Ctrl|Opt|Shift|Fn)\+/);

    prefix += symbols[match[1]];
    name = name.slice(match[0].length);
  }

  return prefix + (specialKeys[name] || name);
}

function detailGroups() {
  const grouped = new Map();

  for (const row of inputData?.details || []) {
    if (!grouped.has(row.category)) {
      grouped.set(row.category, []);
    }

    grouped.get(row.category).push(row);
  }

  return grouped;
}

function showDetails(parent) {
  const groups = detailGroups();

  for (const [category, label] of Object.entries(categoryLabels)) {
    const rows = groups.get(category);

    if (!rows?.length) continue;

    const node = card(label);
    const max = Math.max(1, ...rows.map(r => Number(r.count)));

    for (const row of rows) {
      const item = el('div', undefined, 'detail-row');
      const track = el('div', undefined, 'detail-track');
      const fill = el('span');

      fill.style.width = `${Number(row.count) / max * 100}%`;

      track.append(fill);

      item.append(
        el('div', displayInputName(row)),
        track,
        el('div', Number(row.count).toLocaleString(), 'count')
      );

      node.append(item);
    }

    parent.append(node);
  }

  if (!groups.size) {
    parent.append(card('暂无输入记录'));
  }
}

function showDatabase(parent) {
  const node = card('KeyCatStatistics.sqlite');

  const started = inputData.started_ms
    ? new Date(inputData.started_ms).toLocaleString()
    : '尚未建立';

  const status = {
    ready: '正常',
    pending: '存在尚未提交的数据',
    unavailable: '数据库不可用'
  }[inputData.status] || '未知';

  const fields = [
    ['数据库状态', status],
    ['统计开始时间', started],
    ['数据库及 WAL 大小',
      `${(Number(inputData.bytes || 0) / 1024).toFixed(1)} KB`],
    ['待提交计数', String(inputData.pending || 0)],
    ['存储粒度', '分钟聚合'],
    ['数据库结构版本', '1'],
    ['日志模式', 'WAL'],
    ['剪贴板内容', '不保存'],
    ['原始输入序列', '不保存'],
    ['原始触点坐标', '不保存'],
    ['云端同步', '未启用']
  ];

  for (const [label, value] of fields) {
    const row = el('div', undefined, 'db-row');
    row.append(el('span', label, 'hint'), el('span', value));
    node.append(row);
  }

  const actions = el('div', undefined, 'archive-actions');
  const manage = el('button', '导出、备份与恢复');
  manage.onclick = () => switchPage('backup');
  actions.append(manage); node.append(actions);
  parent.append(node);
}

function renderInputStats() {
  if (!inputData) return;

  const parent = $stats('inputDashboard');
  parent.replaceChildren();

  if (inputData.status === 'unavailable') {
    parent.append(card('数据库暂时不可用'));
    $stats('statisticsNotice').textContent =
      '新统计尚未提交；原有小猫记忆不受影响。';
    return;
  }

  if (inputData.status === 'invalid_range') {
    parent.append(card('日期范围无效'));
    return;
  }

  if (inputPage === 'today' || inputPage === 'history') {
    showMetrics(parent);
    showTrend(parent);
  } else if (inputPage === 'input') {
    showDetails(parent);
  } else {
    showDatabase(parent);
  }

  const started = inputData.started_ms
    ? new Date(inputData.started_ms).toLocaleString()
    : '尚未建立';

  $stats('statisticsNotice').textContent =
    `新增统计自 ${started} 起累计。` +
    '快捷键与按键可能重合，不直接相加。' +
    (inputData.status === 'pending'
      ? ' 当前仅显示已提交数据。'
      : ' 数据仅保存在本机。');
}

window.initInputStats = result => {
  if (['achievements', 'clipboard', 'backup'].includes(inputPage)) return;
  if (!result || result.range !== queryRange()) return;

  inputData = result;
  renderInputStats();
};

// Preserve the existing cat illustration and daily memory export.
function drawExpandedCard() {
  const original = inputPage === 'today' && data
    ? drawCard() : null;

  const details = [];

  for (const [category, rows] of detailGroups()) {
    details.push([categoryLabels[category] || category, null]);

    for (const row of rows) {
      details.push([
        displayInputName(row),
        Number(row.count).toLocaleString()
      ]);
    }
  }

  const trend = trendRows();
  const visibleTrend = trend.slice(-120);

  const W = 560;
  const originalH = original
    ? original.height / original.width * W
    : 0;

  const H = Math.ceil(
    originalH + 280 +
    details.length * 25 +
    visibleTrend.length * 22 + 120
  );

  const canvas = document.createElement('canvas');
  canvas.width = W * 2;
  canvas.height = H * 2;

  const g = canvas.getContext('2d');
  g.scale(2, 2);

  g.fillStyle = '#f7f2e4';
  g.fillRect(0, 0, W, H);

  if (original) {
    g.drawImage(original, 0, 0, W, originalH);
  }

  let y = originalH + 32;

  function line(label, value, heading = false) {
    g.textAlign = 'left';
    g.fillStyle = heading ? '#2a2722' : '#8a8274';
    g.font = `${heading ? 650 : 400} 15px -apple-system`;
    g.fillText(label, 24, y);

    if (value !== null) {
      g.textAlign = 'right';
      g.fillStyle = '#2a2722';
      g.fillText(value, W - 24, y);
    }

    y += 25;
  }

  line('KeyCat 输入统计', null, true);
  line(`范围：${queryRange()}`, null);

  for (const [, label, categories] of metricGroups) {
    line(label, sum(categories).toLocaleString());
  }

  y += 15;

  line('输入详情', null, true);

  for (const [label, value] of details) {
    line(label, value, value === null);
  }

  y += 15;

  line('趋势统计', null, true);

  if (trend.length > visibleTrend.length) {
    line('显示最近 120 条分类趋势记录；完整数据请导出 CSV', null);
  }

  for (const [period, count] of visibleTrend) {
    line(period, count.toLocaleString());
  }

  return canvas;
}

for (const button of $stats('statsTabs').querySelectorAll('button')) {
  button.onclick = () => switchPage(button.dataset.page);
}

$stats('statsRange').onchange = () => {
  $stats('customRange').hidden =
    $stats('statsRange').value !== 'custom';

  requestStats();
};

// Precise range inputs are initialized by stats-precise.js.

$stats('applyRange').onclick = requestStats;
$stats('refresh').addEventListener('click', requestStats);

window.addEventListener('load', requestStats);
