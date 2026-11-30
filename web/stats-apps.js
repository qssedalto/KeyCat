'use strict';

let selectedApplication = null;

const appEventLabels = {

  app_event_first_use: '开始使用（旧版）',
  app_event_open: '打开应用',
  app_event_quit: '退出应用',
  app_event_activate: '切换应用',
  app_event_exit: '结束运行',
  app_event_hide: '隐藏应用',
  app_event_unhide: '恢复显示',

  app_event_window_created: '新建窗口',
  app_event_window_closed: '关闭窗口',

  app_event_window_added: '旧版窗口新增推断（不可靠）',
  app_event_window_removed: '旧版窗口减少推断（不可靠）',

  app_event_minimize: '最小化窗口',
  app_event_restore: '恢复窗口',

  app_event_maximize: '最大化',
  app_event_fullscreen: '进入全屏',
  app_event_normal: '恢复普通窗口',

  app_event_left: '靠左排列',
  app_event_right: '靠右排列',

  app_event_top_left: '左上排列',
  app_event_top_right: '右上排列',
  app_event_bottom_left: '左下排列',
  app_event_bottom_right: '右下排列',

  app_event_folder: '打开文件夹'
};

const appInputLabels = {

  app_input_keyboard: '键盘按键',
  app_input_modifier: '修饰键',
  app_input_repeat: '自动重复',
  app_input_shortcut: '组合快捷键',

  app_input_mouse: '鼠标点击',
  app_input_scroll: '鼠标滚动',

  app_input_trackpad: '妙控板点按',
  app_input_gesture: '妙控板手势',

  app_input_copy: '复制',
  app_input_paste: '粘贴请求'
};

function appDuration(ms) {

  const seconds = Math.floor(
    Number(ms || 0) / 1000
  );

  const hours = Math.floor(seconds / 3600);

  const minutes = Math.floor(
    seconds % 3600 / 60
  );

  if (hours > 0) {
    return `${hours} 小时 ${minutes} 分`;
  }

  if (minutes > 0) {
    return `${minutes} 分 ${seconds % 60} 秒`;
  }

  return `${seconds} 秒`;
}

function applicationRows() {

  const map = new Map();

  for (const row of inputData?.app_activity || []) {

    const id = row.source;

    if (!map.has(id)) {

      map.set(id, {
        id,
        name: row.name,
        values: {}
      });
    }

    const item = map.get(id);

    item.values[row.category] =
      (item.values[row.category] || 0) +
      Number(row.count || 0);
  }

  return [...map.values()].sort(
    (a,b) =>

      (b.values.app_active_ms || 0) -
      (a.values.app_active_ms || 0)
  );
}

function appDetailRow(label, value) {

  const row = el('div', undefined, 'detail-row');

  row.style.display = 'flex';

  row.style.justifyContent = 'space-between';

  row.append(
    el('span', label),
    el('span', value, 'count')
  );

  return row;
}

function showApplicationActivity(parent) {

  const rows = applicationRows();

  const totals = {};

  for (const app of rows) {

    for (const [key, value] of
         Object.entries(app.values)) {

      totals[key] =
        (totals[key] || 0) + value;
    }
  }

  const summary = card('应用活动总览');

  const grid = el(
    'div',
    undefined,
    'metric-grid'
  );

  for (const [label, value] of [

    [
      '活跃使用时间',
      appDuration(totals.app_active_ms)
    ],

    [
      '前台使用时间',
      appDuration(totals.app_foreground_ms)
    ],

    [
      '记录的应用',
      rows.length.toLocaleString()
    ],

    [
      '键盘输入',
      (totals.app_input_keyboard || 0)
        .toLocaleString()
    ]

  ]) {

    const item = el('div');

    item.append(
      el('div', label, 'hint'),
      el('div', value, 'metric-value')
    );

    grid.append(item);
  }

  summary.append(grid);

  summary.append(
    el(
      'p',
      '',
      'hint'
    )
  );

  parent.append(summary);

  const ranking = card('应用使用时长排行');

  const maximum = Math.max(
    1,

    ...rows.map(
      r => r.values.app_active_ms || 0
    )
  );

  for (const app of rows) {

    const block = el('details');

    block.open =
      selectedApplication === app.id;

    block.style.borderTop =
      '1px solid var(--line)';

    block.style.padding = '10px 0';

    const header = el('summary');

    header.style.cursor = 'pointer';

    header.textContent =
      app.name +
      ' · ' +
      appDuration(app.values.app_active_ms);

    block.append(header);

    const track = el(
      'div',
      undefined,
      'detail-track'
    );

    track.style.margin = '8px 0';

    const bar = el('span');

    bar.style.width =
      (app.values.app_active_ms || 0) /
      maximum * 100 + '%';

    track.append(bar);
    block.append(track);

    block.append(
      el('p', app.id, 'hint')
    );

    block.append(
      appDetailRow(
        '前台时间',
        appDuration(
          app.values.app_foreground_ms
        )
      )
    );

    block.append(
      appDetailRow(
        '活跃时间',
        appDuration(
          app.values.app_active_ms
        )
      )
    );

    for (const [key, label] of
         Object.entries(appInputLabels)) {

      block.append(

        appDetailRow(
          label,
          Number(
            app.values[key] || 0
          ).toLocaleString()
        )
      );
    }

    for (const [key, label] of
         Object.entries(appEventLabels)) {

      if (!app.values[key]) continue;

      block.append(

        appDetailRow(
          label,
          Number(
            app.values[key]
          ).toLocaleString()
        )
      );
    }

    block.addEventListener(
      'toggle',
      () => {

        if (block.open) {
          selectedApplication = app.id;
        } else if (
          selectedApplication === app.id
        ) {
          selectedApplication = null;
        }
      }
    );

    ranking.append(block);
  }

  if (!rows.length) {

    ranking.append(
      el(
        'p',
        '尚未采集应用活动。使用其他 App 后刷新统计。',
        'hint'
      )
    );
  }

  parent.append(ranking);

  const recent = card('最近系统活动');

  const events = inputData?.app_recent || [];

  for (const event of events) {

    const row = el('div');

    row.style.padding = '9px 0';

    row.style.borderBottom =
      '1px solid var(--line)';

    row.append(

      el(
        'div',
        (appEventLabels[event.category] ||
         event.category) +
        ' · ' +
        event.name
      ),

      el(
        'div',
        new Date(
          Number(event.time_ms)
        ).toLocaleString(),
        'hint'
      )
    );

    recent.append(row);
  }

  if (inputData?.app_recent_truncated) recent.append(el('p','仅展示最新 1,000 条系统活动；完整记录可通过缩短时间范围或导出 CSV 查看。','hint'));

  if (!events.length) {

    recent.append(
      el('p', '暂无活动记录', 'hint')
    );
  }

  recent.append(
    el(
      'p',
      '',
      'hint'
    )
  );

  parent.append(recent);
}
