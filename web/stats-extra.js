'use strict';

let inputData = null;
let inputPage = 'today';
let trendMetric = 'keyboard';

const categoryLabels = {
  keyboard: '键盘按键',
  controller_button: '游戏手柄按键',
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
  'Ordinary key': '普通按键（旧记录，未细分）',
  'Character key (anonymous)': '字符按键（活动次数）',
  'Shortcut base key': '快捷键基础按键',
  'Character repeat': '字符自动重复',
  'Unclassified key': '其他未分类按键',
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
  ['controller', '游戏手柄按键', ['controller_button']],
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
  if (inputPage === 'features') { window.requestOptionalFeatures?.(); return; }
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
  $stats('optionalFeatures').hidden = page !== 'features';
  $stats('inputDashboard').hidden = page === 'features';
  $stats('statisticsNotice').textContent = '';

  $stats('legacyToday').hidden = page !== 'today';
  $stats('rangeControls').hidden =
    !['history', 'input', 'apps'].includes(page);

  $stats('save').hidden = page === 'features';
  $stats('save').disabled = !['today', 'history', 'input'].includes(page);

  for (const b of $stats('statsTabs').querySelectorAll('button')) {
    b.classList.toggle('selected', b.dataset.page === page);
  }

  inputData = null;
  $stats('inputDashboard').replaceChildren();
  requestStats();
}

function showPointerDistances(parent) {
  const rows = inputData?.details || [];

  const node = card('鼠标与妙控板距离');

  const descriptions = [
    ['mouse', '鼠标'],
    ['trackpad', '妙控板']
  ];

  const grid = el(
    'div',
    undefined,
    'metric-grid'
  );

  function total(category, source, prefix = '') {
    return rows
      .filter(r =>
        r.category === category &&
        r.source === source &&
        r.name.startsWith(prefix)
      )
      .reduce(
        (n, r) => n + Number(r.count),
        0
      ) / 1000;
  }

  function add(label, value, unit) {
    const item = el('div');

    item.append(
      el('div', label, 'hint'),
      el(
        'div',
        value.toLocaleString('zh-CN', {
          maximumFractionDigits: 3
        }) + ' ' + unit,
        'metric-value'
      )
    );

    grid.append(item);
  }

  for (const [source, label] of descriptions) {
    add(
      label + '系统事件位移',
      total('pointer_distance_mpt', source),
      'pt'
    );

    for (const [axis, name] of [
      ['Vertical', '纵向'],
      ['Horizontal', '横向']
    ]) {
      add(
        label + name + '滚动',
        total('scroll_distance_mpt', source, axis),
        'pt'
      );

      const lines = total(
        'scroll_distance_mline',
        source,
        axis
      );

      if (lines > 0) {
        add(
          label + name + '离散滚动',
          lines,
          '行'
        );
      }
    }
  }

  function physical(label, category, source, name) {
    const matching = rows.filter(r => r.category === category && r.source === source && r.name === name);
    if (!matching.length) {
      const item = el('div');
      item.append(el('div', label, 'hint'), el('div', '无测量记录', 'metric-value'));
      grid.append(item);
      return;
    }
    const mm = matching.reduce((n, r) => n + Number(r.count), 0) / 1000;
    const [v, unit] = mm >= 1000000 ? [mm / 1000000, 'km'] : mm >= 1000 ? [mm / 1000, 'm'] : mm >= 10 ? [mm / 10, 'cm'] : [mm, 'mm'];
    add(label, v, unit);
  }
  physical('鼠标物理路程（校准后）', 'physical_distance_um', 'mouse', 'Movement');
  if (rows.some(r => r.category === 'raw_distance_mcount' && r.source === 'mouse')) {
    add('鼠标原始 HID 路程', total('raw_distance_mcount', 'mouse'), 'counts');
  }
  for (const [category, suffix] of [['physical_distance_um','（校准）'], ['physical_distance_estimated_um','（标称尺寸估算）']]) {
    if (category === 'physical_distance_estimated_um' && !rows.some(r => r.category === category)) continue;
    physical('妙控板手指总路程' + suffix, category, 'trackpad', 'Finger total');
    physical('妙控板质心路程' + suffix, category, 'trackpad', 'Centroid');
    for (const [n, label] of [['1','单指'], ['2','双指'], ['3','三指'], ['4+','四指及以上']]) {
      physical(label + '手指累计路程' + suffix, category, 'trackpad', 'Fingers ' + n);
    }
  }
  node.append(grid);

  parent.append(node);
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

  showPointerDistances(parent);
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
  if (row.category === 'controller_button') return row.name;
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
    if (row.category.startsWith("physical_distance_") || row.category.startsWith("raw_distance_")) continue;
    if (!grouped.has(row.category)) {
      grouped.set(row.category, []);
    }

    grouped.get(row.category).push(row);
  }

  return grouped;
}



const expandedCharacterGroups = new Set();

function installCharacterStyles() {
  if (document.getElementById('characterCompactStyle')) {
    return;
  }

  const style = document.createElement('style');
  style.id = 'characterCompactStyle';

  style.textContent = `
    .character-compact-summary {
      display: grid;
      grid-template-columns: repeat(2, minmax(0,1fr));
      gap: 10px;
      margin-bottom: 12px;
    }

    .character-compact-metric {
      padding: 10px 12px;
      border: 1px solid var(--line);
      border-radius: 9px;
    }

    .character-compact-number {
      font-size: 21px;
      font-weight: 650;
      margin-top: 3px;
      font-variant-numeric: tabular-nums;
    }

    .character-group {
      border-top: 1px solid var(--line);
      margin: 0;
    }

    .character-group summary {
      display: flex;
      align-items: center;
      gap: 9px;
      cursor: pointer;
      list-style: none;
      padding: 11px 2px;
      user-select: none;
      font-size: 13px;
      font-weight: 550;
    }

    .character-group summary::-webkit-details-marker {
      display: none;
    }

    .character-chevron {
      display: inline-block;
      width: 7px;
      height: 7px;
      border-right: 1.5px solid var(--muted);
      border-bottom: 1.5px solid var(--muted);
      transform: rotate(-45deg);
      transition: transform 0.15s ease;
      margin: 0 3px;
    }

    .character-group[open] .character-chevron {
      transform: rotate(45deg);
    }

    .character-dot {
      width: 7px;
      height: 7px;
      border-radius: 50%;
    }

    .character-group-count {
      margin-left: auto;
      font-variant-numeric: tabular-nums;
    }

    .character-group-body {
      padding: 0 3px 10px 23px;
    }

    .character-compact-row {
      display: grid;
      grid-template-columns: 28px minmax(0,1fr) 48px;
      align-items: center;
      gap: 10px;
      min-height: 29px;
      font-size: 13px;
    }

    .character-compact-row .count {
      text-align: right;
      font-variant-numeric: tabular-nums;
    }
  `;

  document.head.append(style);
}

function showCharacterFrequency(parent, detailed = true) {
  installCharacterStyles();

  const records = inputData?.character_frequency || [];
  const node = card('字符使用统计');

  const groups = [
    ['char_daily_lower', '小写字母', '#7a9bca'],
    ['char_daily_upper', '大写字母', '#9c83c1'],
    ['char_daily_digit', '数字', '#69a38b'],
    ['char_daily_symbol', '标点与符号', '#d39a59'],
    ['char_daily_keypad', '数字小键盘', '#788f9e']
  ];

  const total = records.reduce(
    (n, row) => n + Number(row.count), 0
  );

  const shifted = records
    .filter(r => String(r.source).startsWith('character_daily_shift'))
    .reduce((n, r) => n + Number(r.count), 0);

  const summary = el(
    'div',
    undefined,
    'character-compact-summary'
  );

  for (const [label, count] of [
    ['字符输入次数', total],
    ['Shift + 字符', shifted]
  ]) {
    const item = el(
      'div',
      undefined,
      'character-compact-metric'
    );

    item.append(
      el('div', label, 'hint'),
      el(
        'div',
        count.toLocaleString(),
        'character-compact-number'
      )
    );

    summary.append(item);
  }

  node.append(summary);

  const chineseCount = records
    .filter(r => String(r.source).endsWith('_zh'))
    .reduce((n,r) => n + Number(r.count), 0);

  const englishCount = records
    .filter(r => String(r.source).endsWith('_en'))
    .reduce((n,r) => n + Number(r.count), 0);

  const oldCount = Math.max(
    0, total - chineseCount - englishCount
  );

  const languageSummary = el(
    'div',
    undefined,
    'hint'
  );

  languageSummary.style.padding = '3px 0 8px';

  languageSummary.textContent =
    '中文模式 ' + chineseCount.toLocaleString() +
    ' 次 · 英文模式 ' +
    englishCount.toLocaleString() + ' 次' +
    (oldCount > 0
      ? ' · 旧记录未区分语言 ' +
        oldCount.toLocaleString() + ' 次'
      : '');

  node.append(languageSummary);

  const languageBar = el('div');

  Object.assign(languageBar.style, {
    display: 'flex',
    height: '6px',
    borderRadius: '4px',
    overflow: 'hidden',
    background: 'var(--line)',
    marginBottom: '12px'
  });

  if (total > 0) {
    for (const [count, color] of [
      [chineseCount, '#d39a59'],
      [englishCount, '#7a9bca'],
      [oldCount, '#a59d8d']
    ]) {
      if (count <= 0) continue;

      const part = el('span');

      part.style.width =
        count / total * 100 + '%';

      part.style.background = color;

      languageBar.append(part);
    }
  }

  node.append(languageBar);

  for (const [category, label, color] of groups) {
    const counts = new Map();

    for (const row of records) {
      if (row.category !== category) continue;

      const item = counts.get(row.name) || {
        count: 0,
        shift: 0
      };

      item.count += Number(row.count);

      if (String(row.source).startsWith('character_daily_shift')) {
        item.shift += Number(row.count);
      }

      counts.set(row.name, item);
    }

    const sorted = [...counts.entries()]
      .sort((a,b) =>
        b[1].count - a[1].count ||
        a[0].localeCompare(b[0])
      );

    const groupTotal = sorted.reduce(
      (n, item) => n + item[1].count, 0
    );

    const details = el(
      'details',
      undefined,
      'character-group'
    );

    details.open = expandedCharacterGroups.has(category);

    const heading = el('summary');

    const chevron = el(
      'span',
      undefined,
      'character-chevron'
    );

    const dot = el(
      'span',
      undefined,
      'character-dot'
    );

    dot.style.background = color;

    heading.append(
      chevron,
      dot,
      el('span', label),
      el(
        'span',
        groupTotal.toLocaleString(),
        'character-group-count'
      )
    );

    details.append(heading);

    const body = el(
      'div',
      undefined,
      'character-group-body'
    );

    const max = Math.max(
      1, ...sorted.map(item => item[1].count)
    );

    if (!sorted.length) {
      body.append(el('p', '暂无记录', 'hint'));
    }

    for (const [character, item] of sorted) {
      const row = el(
        'div',
        undefined,
        'character-compact-row'
      );

      const key = el('span', character);

      key.style.fontFamily = 'monospace';
      key.style.fontWeight = '600';
      key.title = `Shift 输入 ${item.shift} 次`;

      const track = el(
        'div',
        undefined,
        'detail-track'
      );

      const fill = el('span');
      fill.style.width =
        item.count / max * 100 + '%';

      fill.style.background = color;
      track.append(fill);

      row.append(
        key,
        track,
        el(
          'span',
          item.count.toLocaleString(),
          'count'
        )
      );

      body.append(row);
    }

    details.append(body);

    details.addEventListener('toggle', () => {
      if (details.open) {
        expandedCharacterGroups.add(category);
      } else {
        expandedCharacterGroups.delete(category);
      }
    });

    node.append(details);
  }

  node.append(el(
    'p',
    '',
    'hint'
  ));

  if (inputData?.character_from_ms !== undefined &&
      inputData?.character_to_ms !== undefined) {
    const from = new Date(inputData.character_from_ms);
    const to = new Date(inputData.character_to_ms - 1);

    node.append(el(
      'p',
      '字符统计日期：' +
      from.toLocaleDateString() +
      ' — ' +
      to.toLocaleDateString(),
      'hint'
    ));
  }

  parent.append(node);
}

function showDetails(parent) {
  showCharacterFrequency(parent, true);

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
  const node = card('DeskCatStatistics.sqlite');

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
    showCharacterFrequency(parent, false);
    showTrend(parent);
  } else if (inputPage === 'apps') {

    showApplicationActivity(parent);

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
    '' +
    (inputData.status === 'pending'
      ? ' 当前仅显示已提交数据。'
      : ' ');
}

window.initInputStats = result => {
  if (['achievements', 'clipboard', 'backup', 'features'].includes(inputPage)) return;
  if (!result || result.range !== queryRange()) return;

  inputData = result;
  renderInputStats();
};

// Preserve the existing cat illustration and daily memory export.
function drawExpandedCard() {
  const original = inputPage === 'today' && data
    ? drawCard() : null;

  const details = [];

  if (inputData?.character_frequency?.length) {
    const characters = new Map();

    for (const row of inputData.character_frequency) {
      characters.set(
        row.name,
        (characters.get(row.name) || 0) +
          Number(row.count)
      );
    }

    details.push(['每日字符频率', null]);

    for (const [name, count] of [...characters.entries()]
      .sort((a,b) => b[1] - a[1])) {
      details.push([name, count.toLocaleString()]);
    }
  }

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

  line('DeskCat 输入统计', null, true);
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
