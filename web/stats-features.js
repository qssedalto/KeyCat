'use strict';
(() => {
  const catalog = [
  [
    "输入设备",
    "高级输入反馈与设备适配",
    [
      [
        "keyboardAdvanced",
        "高级键盘反馈",
        "功能键图标及扩展按键表现"
      ],
      [
        "capsLock",
        "Caps Lock 状态",
        "独立的大写锁定状态与长按反馈"
      ],
      [
        "characterPresentation",
        "输入语言识别",
        "根据输入模式调整字符表现"
      ],
      [
        "mouseAdvanced",
        "高级鼠标支持",
        "额外功能键、滚动与鼠标反馈"
      ],
      [
        "trackpad",
        "Apple 妙控板",
        "触控姿势、多指手势及外设切换"
      ]
    ]
  ],
  [
    "输入统计",
    "输入数据采集与历史查询",
    [
      [
        "inputStatistics",
        "精确输入统计",
        "记录扩展输入事件，关闭不清除历史"
      ],
      [
        "keyboardStatistics",
        "键盘统计",
        "按键及修饰键分类"
      ],
      [
        "characterStatistics",
        "字符频率",
        "按日汇总字符类别"
      ],
      [
        "shortcutStatistics",
        "快捷键统计",
        "组合快捷键计数"
      ],
      [
        "repeatStatistics",
        "重复按键统计",
        "长按自动重复计数"
      ],
      [
        "mouseStatistics",
        "鼠标统计",
        "点击与滚动计数"
      ],
      [
        "trackpadStatistics",
        "妙控板统计",
        "接触、点按及手势计数"
      ],
      [
        "pointerDistance",
        "物理移动距离",
        "鼠标与妙控板移动距离"
      ],
      [
        "clipboardStatistics",
        "复制粘贴次数",
        "仅记录操作统计"
      ],
      [
        "catInteractionStatistics",
        "猫咪互动统计",
        "抚摸、休息等扩展事件"
      ],
      [
        "dailyRewards",
        "小鱼干历史",
        "每日奖励持久化记录及历史查询"
      ],
      [
        "statisticsQueries",
        "历史统计查询",
        "历史趋势、输入详情等数据查询"
      ]
    ]
  ],
  [
    "应用与窗口",
    "应用活动与窗口状态监控",
    [
      [
        "appActivity",
        "应用活动监控",
        "应用打开、退出、切换及使用时间"
      ],
      [
        "appInputStatistics",
        "应用输入统计",
        "按应用归类输入次数"
      ],
      [
        "windowActivity",
        "窗口活动监控",
        "创建、关闭、全屏、最小化与排列"
      ],
      [
        "rectangle",
        "Rectangle 集成",
        "识别第三方窗口排列操作"
      ]
    ]
  ],
  [
    "系统状态反馈",
    "macOS 系统操作及视觉反馈",
    [
      [
        "systemVolume",
        "音量反馈",
        "音量与静音状态变化"
      ],
      [
        "systemBrightness",
        "亮度反馈",
        "显示器亮度状态"
      ],
      [
        "monitorControl",
        "MonitorControl 集成",
        "外接显示器亮度识别"
      ],
      [
        "spotlight",
        "Spotlight 聚焦",
        "聚焦打开与关闭"
      ],
      [
        "missionControl",
        "调度中心",
        "Mission Control 操作反馈"
      ],
      [
        "showDesktop",
        "显示桌面",
        "桌面显示与窗口恢复"
      ],
      [
        "screenLock",
        "锁屏反馈",
        "锁屏快捷操作提示"
      ],
      [
        "customFocus",
        "自定义专注模式反馈",
        "仅控制明确识别的自定义模式；内置模式不受影响"
      ],
      [
        "dictation",
        "听写状态",
        "系统听写及相关状态反馈"
      ],
      [
        "mediaFeedback",
        "媒体控制反馈",
        "播放、暂停及切歌提示"
      ],
      [
        "systemFeedbackOverlay",
        "系统反馈提示",
        "扩展系统状态视觉提示；内置专注模式除外"
      ]
    ]
  ],
  [
    "音乐与律动",
    "听歌姿势与节拍分析",
    [
      [
        "musicPlayback",
        "播放器状态识别",
        "Apple Music 与 Spotify 播放状态"
      ],
      [
        "musicPose",
        "音乐专属姿势",
        "听歌时收起外设并保留输入记录"
      ],
      [
        "musicAudio",
        "实时音频节拍",
        "系统声音分析及自动 BPM"
      ],
      [
        "musicManualTempo",
        "手动节拍",
        "自定义 BPM 与手动跟拍"
      ]
    ]
  ],
  [
    "剪贴板历史",
    "本地历史、原件归档及操作",
    [
      [
        "clipboardHistory",
        "剪贴板历史",
        "允许本地历史模块；仍需原有保存授权"
      ],
      [
        "clipboardText",
        "文本历史",
        "保存已授权的文本"
      ],
      [
        "clipboardFiles",
        "文件及文件夹历史",
        "保存已授权的文件及文件夹原件"
      ],
      [
        "clipboardImages",
        "图片历史",
        "保存已授权的原始图片"
      ],
      [
        "clipboardMirror",
        "原件镜像",
        "本地文件镜像及补充导出"
      ],
      [
        "clipboardOperations",
        "历史操作",
        "重新复制、收藏及手动清理"
      ]
    ]
  ],
  [
    "区域截图",
    "截图引擎与选区工具",
    [
      [
        "capture",
        "区域截图",
        "允许截图工作流；仍需屏幕录制权限"
      ],
      [
        "captureShortcut",
        "截图快捷键",
        "Fn + F3 快捷启动"
      ],
      [
        "captureSound",
        "截图提示音",
        "截图完成时播放系统提示音"
      ],
      [
        "captureZoom",
        "选区缩放",
        "滚轮与妙控板捏合缩放"
      ],
      [
        "captureMagnifier",
        "像素放大镜",
        "Option 放大镜、取色与坐标"
      ],
      [
        "capturePrecision",
        "精细选区",
        "像素移动、正方形及移动选区"
      ]
    ]
  ],
  [
    "截图卡片与 OCR",
    "悬浮图片、输出与文字识别",
    [
      [
        "captureCards",
        "截图悬浮卡片",
        "允许截图卡片工作流；保留已存在的图片"
      ],
      [
        "cardZoom",
        "卡片手势缩放",
        "通过手势调整卡片尺寸"
      ],
      [
        "cardOpacity",
        "卡片透明度",
        "切换悬浮图片透明度"
      ],
      [
        "cardStash",
        "边缘收纳",
        "将悬浮卡片收纳至屏幕边缘"
      ],
      [
        "cardCopy",
        "图片及文字复制",
        "复制卡片中的图片或 OCR 文本"
      ],
      [
        "cardSave",
        "卡片保存",
        "保存截图 PNG"
      ],
      [
        "cardCloudSave",
        "iCloud 截图输出",
        "关闭后改为本地图片目录"
      ],
      [
        "cardClickThrough",
        "卡片鼠标穿透",
        "允许现有鼠标穿透设置生效"
      ],
      [
        "ocr",
        "OCR 文字识别",
        "Apple Vision 离线中英文识别"
      ],
      [
        "ocrEditing",
        "OCR 结果编辑",
        "允许编辑识别结果"
      ]
    ]
  ],
  [
    "图片自动化",
    "iCloud 图片整理与媒体输出",
    [
      [
        "screenshotOrganizer",
        "截图自动整理",
        "按创建时间重命名；延迟一小时"
      ],
      [
        "cameraOrganizer",
        "iPad 互通相机整理",
        "按创建时间重命名；延迟一分钟"
      ],
      [
        "sketchOrganizer",
        "iPad 速绘整理",
        "按创建时间重命名；延迟一分钟"
      ],
      [
        "cloudImageDownloads",
        "待整理图片下载",
        "自动请求下载需要整理的云端图片"
      ],
      [
        "imageOrganizeNow",
        "立即整理",
        "允许手动跳过整理延迟"
      ],
      [
        "gifCloudOutput",
        "GIF 云端输出",
        "关闭后使用本地图片目录"
      ]
    ]
  ],
  [
    "数据库与备份",
    "数据维护、导出及备份恢复",
    [
      [
        "databaseTools",
        "数据库工具",
        "控制数据库检查、定位及导出"
      ],
      [
        "csvExport",
        "CSV 导出",
        "导出统计记录"
      ],
      [
        "databaseIntegrity",
        "数据库检查",
        "手动执行 SQLite 完整性检查"
      ],
      [
        "databaseReveal",
        "定位数据库",
        "在 Finder 中显示数据库"
      ],
      [
        "backup",
        "统计备份",
        "手动备份统计与猫咪记忆"
      ],
      [
        "autoBackup",
        "自动备份",
        "允许原有每小时备份计划"
      ],
      [
        "restoreBackup",
        "合并恢复",
        "允许从备份非破坏性恢复"
      ]
    ]
  ]
];
  const root = document.getElementById('optionalFeatures');
  const make = (tag, text, cls) => { const n = document.createElement(tag); if (text !== undefined) n.textContent = text; if (cls) n.className = cls; return n; };
  const names = new Map(catalog.flatMap(g => g[2].map(f => [f[0], f[1]])));
  const rows = new Map(), sections = [];
  let states = new Map(), pending = false, timeout = 0, searching = false;
  let openBeforeSearch = new Set();
  const intro = make('header', undefined, 'features-intro');
  const title = make('h1', '可选功能'); title.id = 'optionalFeaturesTitle';
  intro.append(title, make('p', '按分类展开管理 DeskCat 的扩展功能。关闭功能不会删除历史记录，也不影响原版猫咪的基础互动。'),
    make('p', '开关表示是否允许功能执行，不代表已获得权限或正在运行；需额外启用的功能会单独注明。'));
  const toolbar = make('div', undefined, 'features-toolbar');
  const search = make('input', undefined, 'features-search'); search.type = 'search'; search.placeholder = '搜索功能'; search.setAttribute('aria-label', '搜索可选功能');
  const count = make('span', '正在读取…', 'features-count'); toolbar.append(search, count);
  const status = make('div', '', 'feature-status'); status.setAttribute('role', 'status'); status.setAttribute('aria-live', 'polite');
  root.append(intro, toolbar, status);
  for (const [groupName, groupDesc, items] of catalog) {
    const group = make('details', undefined, 'feature-group');
    const summary = make('summary');
    const arrow = make('span', undefined, 'feature-chevron'); arrow.setAttribute('aria-hidden', 'true');
    const label = make('span', undefined, 'feature-group-title'); label.append(make('strong', groupName), make('small', groupDesc));
    const tally = make('span', items.length + ' 项', 'feature-group-count');
    summary.append(arrow, label, tally);
    const body = make('div', undefined, 'feature-rows');
    for (const [id, name, desc] of items) {
      const row = make('div', undefined, 'feature-row');
      const text = make('div', undefined, 'feature-row-label');
      const nameLabel = make('label', name, 'feature-row-name'); nameLabel.htmlFor = 'feature-' + id;
      const description = make('span', desc, 'feature-row-desc'); description.id = 'feature-desc-' + id;
      const note = make('span', '', 'feature-row-note'); note.id = 'feature-note-' + id; note.hidden = true;
      text.append(nameLabel, description, note);
      const control = make('input'); control.type = 'checkbox'; control.setAttribute('switch', '');
      control.id = 'feature-' + id; control.disabled = true;
      control.setAttribute('aria-describedby', description.id + ' ' + note.id);
      control.addEventListener('change', () => {
        const state = states.get(id);
        if (pending || !state || parentBlocked(state)) { refreshRows(); return; }
        request('set', { id, enabled: control.checked });
      });
      row.append(text, control); body.append(row);
      rows.set(id, { row, control, note, name, desc, groupName });
    }
    group.append(summary, body); root.append(group);
    sections.push({ group, tally, ids: items.map(f => f[0]), groupName, groupDesc });
  }

  function parentBlocked(state) {
    return !!state.dependency && states.get(state.dependency)?.allowed !== true;
  }

  function refreshRows() {
    let allowed = 0;
    for (const [id, refs] of rows) {
      const state = states.get(id);
      const blocked = state && parentBlocked(state);
      refs.control.checked = !!state?.allowed;
      refs.control.disabled = pending || !state || !!blocked;
      refs.row.dataset.blocked = String(!!blocked);
      refs.row.classList.toggle('feature-child', !!state?.dependency);
      const notes = [];
      if (blocked) notes.push('受「' + (names.get(state.dependency) || state.dependency) + '」限制，原设置：' + (state.configured ? '开启' : '关闭'));
      else if (state?.allowed && state.preferenceNote) notes.push(state.preferenceNote);
      refs.note.textContent = notes.join(' · ');
      refs.note.hidden = !notes.length;
      if (state?.allowed) allowed++;
    }
    count.textContent = states.size ? allowed + ' / ' + rows.size + ' 项允许' : rows.size + ' 项功能';
    for (const { tally, ids } of sections) {
      tally.textContent = states.size ? ids.filter(id => states.get(id)?.allowed).length + ' / ' + ids.length + ' 项允许' : ids.length + ' 项';
    }
  }

  function request(action, extra = {}) {
    if (pending) return;
    if (!window.webkit?.messageHandlers?.stats) {
      status.textContent = '请在 DeskCat 应用内打开此页面；浏览器预览无法修改真实配置。';
      return;
    }
    pending = true;
    refreshRows();
    status.textContent = action === 'set' ? '正在保存设置…' : '正在读取设置…';
    clearTimeout(timeout);
    timeout = setTimeout(() => {
      pending = false; refreshRows();
      status.textContent = '未收到应用响应，请点击刷新重新读取真实状态。';
      // Keep stale controls disabled until a fresh authoritative snapshot.
      for (const { control } of rows.values()) control.disabled = true;
    }, 5000);
    try { send({ features: { action, ...extra } }); }
    catch (_) { clearTimeout(timeout); pending = false; status.textContent = '无法连接应用，请重新打开页面。'; refreshRows(); }
  }

  window.requestOptionalFeatures = () => request('status');
  window.initOptionalFeatures = snapshot => {
    clearTimeout(timeout); pending = false;
    if (!Array.isArray(snapshot)) { status.textContent = '应用返回的功能状态无效。'; return; }
    states = new Map(snapshot.filter(s => s && typeof s.id === 'string').map(s => [s.id, s]));
    refreshRows();
    status.textContent = states.size === rows.size && [...rows.keys()].every(id => states.has(id))
      ? '' : '部分功能状态与当前版本不一致，未返回的开关不可操作。';
  };

  search.addEventListener('input', () => {
    const q = search.value.trim().toLocaleLowerCase();
    if (q && !searching) { openBeforeSearch = new Set(sections.filter(s => s.group.open).map(s => s.groupName)); searching = true; }
    for (const section of sections) {
      let hits = 0;
      for (const id of section.ids) {
        const r = rows.get(id);
        const match = !q || (r.name + ' ' + r.desc + ' ' + section.groupName + ' ' + section.groupDesc + ' ' + id).toLocaleLowerCase().includes(q);
        r.row.hidden = !match;
        if (match) hits++;
      }
      section.group.hidden = hits === 0;
      if (q && hits) section.group.open = true;
      else if (!q && searching) section.group.open = openBeforeSearch.has(section.groupName);
    }
    if (!q) searching = false;
  });
  refreshRows();
})();
