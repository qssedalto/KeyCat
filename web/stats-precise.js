'use strict';
// Numeric epoch time drives the chart. Formatting is presentation only.
let preciseResolution = 'auto';
let recentDevice = 'all';
const recentDeviceLabels = {all:'全部事件',keyboard:'键盘与修饰键',shortcut:'组合快捷键',mouse:'鼠标',trackpad:'妙控板',controller:'游戏手柄',other:'其他操作'};
let visibleSeries = new Set(['keyboard','mouse','trackpad','clipboard','shortcut','repeat','cat','controller']);
let focusedDomain = true;
const resolutionLabels = {auto:'自动',ms:'毫秒',second:'秒',minute:'分钟',hour:'小时',day:'天',week:'周',month:'月'};
const seriesDefs = [
  {id:'keyboard',label:'键盘',color:'#cf873d',cats:['keyboard','modifier']},
  {id:'controller',label:'游戏手柄',color:'#6576bc',cats:['controller_button']},
  {id:'mouse',label:'鼠标',color:'#5597cf',cats:['mouse_click','mouse_scroll']},
  {id:'trackpad',label:'妙控板',color:'#56a68a',cats:['trackpad_click','trackpad_gesture','trackpad_contact']},
  {id:'clipboard',label:'剪贴板',color:'#a38bd4',cats:['clipboard_copy','clipboard_paste']},
  {id:'shortcut',label:'快捷键',color:'#d66a82',cats:['shortcut']},
  {id:'repeat',label:'重复按键',color:'#9f9b6b',cats:['key_repeat']},
  {id:'cat',label:'猫咪互动',color:'#bb9972',cats:['cat_event']}
];
categoryLabels.cat_event='猫咪互动事件';
Object.assign(nameLabels,{pets:'抚摸',pushes:'推杯子',breaks:'休息',focus:'番茄钟',blinks:'慢眨眼'});
function formatExactTime(ms, precision=1) {
  if(ms===null||ms===undefined)return '—';
  const d=new Date(Number(ms));
  if(!Number.isFinite(d.getTime())) return '—';
  const p=(n,w=2)=>String(n).padStart(w,'0');
  const date=`${d.getFullYear()}-${p(d.getMonth()+1)}-${p(d.getDate())}`;
  const hm=`${p(d.getHours())}:${p(d.getMinutes())}`;
  return precision>1?`${date} ${hm}（分钟）`:`${date} ${hm}:${p(d.getSeconds())}.${p(d.getMilliseconds(),3)}`;
}
function localInput(d){return formatExactTime(d.getTime()).replace(' ','T');}
$stats('rangeStart').value=localInput(new Date(Date.now()-3600000));
$stats('rangeEnd').value=localInput(new Date());
// Resolution is part of the request identity, so a stale callback cannot replace a new chart.
queryRange=function(){
  let base=inputPage==='today'?'today':inputPage==='database'?'all':$stats('statsRange').value;
  if(base==='custom'){
    const start=new Date($stats('rangeStart').value).getTime(),end=new Date($stats('rangeEnd').value).getTime();
    if(!Number.isFinite(start)||!Number.isFinite(end)||start>end){$stats('statisticsNotice').textContent='请选择有效的起止时间。';return null;}
    base=`customms|${start}|${end}`;
  }
  return `${base}~${preciseResolution}~${recentDevice}`;
};
// Keep the old export method compatible with numeric UTC buckets.
function axisLabel(ms,res,full=false){
  const d=new Date(ms),p=n=>String(n).padStart(2,'0');
  if(res==='ms')return `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}.${String(d.getMilliseconds()).padStart(3,'0')}`;
  if(res==='second')return `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
  if(res==='minute'||res==='hour')return `${full?p(d.getMonth()+1)+'-'+p(d.getDate())+' ':''}${p(d.getHours())}:${p(d.getMinutes())}`;
  // UTC calendar boundaries (same as Nexus), with unambiguous dates.
  return res==='month'?`${d.getUTCFullYear()}-${p(d.getUTCMonth()+1)}`:`${full?d.getUTCFullYear()+'-':''}${p(d.getUTCMonth()+1)}-${p(d.getUTCDate())}`;
}
function nextBucket(t,res){
  const fixed={ms:1,second:1000,minute:60000,hour:3600000,day:86400000,week:604800000};
  if(fixed[res])return t+fixed[res];
  const d=new Date(t);return Date.UTC(d.getUTCFullYear(),d.getUTCMonth()+1,1);
}
function seriesRows(){
  const out=new Map(seriesDefs.map(s=>[s.id,new Map()]));
  for(const row of inputData?.trend||[]){
    const def=seriesDefs.find(s=>s.cats.includes(row.category));
    if(!def)continue;
    const t=Number(row.bucket_ms),m=out.get(def.id);m.set(t,(m.get(t)||0)+Number(row.count));
  }
  return out;
}
trendRows=function(){
  const series=seriesRows(),res=inputData?.resolution||'minute';
  const points=[];
  for(const def of seriesDefs){if(!visibleSeries.has(def.id))continue;
    for(const [t,n] of series.get(def.id))points.push([t,def.label,n]);
  }
  return points.sort((a,b)=>a[0]-b[0]).map(([t,label,n])=>[label+" · "+formatExactTime(t),n]);
};
showMetrics=function(parent){
  const node=card('输入概览');const grid=el('div',undefined,'metric-grid');
  for(const s of seriesDefs){
    const tile=el('div',undefined,'metric-tile'),head=el('div',undefined,'hint');
    const dot=el('span',undefined,'trend-dot');dot.style.background=s.color;
    head.style.display='flex';head.style.alignItems='center';head.style.gap='5px';head.append(dot,el('span',s.label));
    tile.append(head,el('div',sum(s.cats).toLocaleString(),'metric-value'));
    grid.append(tile);
  }
  node.append(grid,el('p','','trend-note'));parent.append(node);
};
const SVG_NS='http://www.w3.org/2000/svg';
function sv(tag,attrs={},text){const n=document.createElementNS(SVG_NS,tag);for(const [k,v] of Object.entries(attrs))n.setAttribute(k,String(v));if(text!==undefined)n.textContent=text;return n;}
function renderPrecisePlot(host, defs, values, res, domainPoints){
  const wrap=el('div',undefined,'precise-plot');
  const points=defs.flatMap(s=>[...values.get(s.id).keys()]);
  if(!points.length){wrap.append(el('p','此范围内没有符合当前精度及分类的事件。','hint'));host.append(wrap);return;}
  const domain=domainPoints.length?domainPoints:points;
  let min=domain.reduce((a,b)=>Math.min(a,b),Infinity),max=domain.reduce((a,b)=>Math.max(a,b),-Infinity);
  const step=Math.max(1,nextBucket(min,res)-min);
  if(focusedDomain){
    const span=Math.max(max-min,step*3),pad=Math.max(step,span*.035);
    min-=pad;max+=pad;
  }else{min=Math.min(min,Number(inputData.trend_from_ms));max=Math.max(max,Number(inputData.trend_to_ms));}
  if(max<=min)max=min+step;
  const W=640,H=220,L=46,R=16,T=10,B=31,pw=W-L-R,ph=H-T-B;
  const x=t=>L+(t-min)/(max-min)*pw;
  const largest=defs.reduce((max,s)=>{for(const value of values.get(s.id).values())max=Math.max(max,value);return max;},1);
  const magnitude=10**Math.floor(Math.log10(largest));
  const ymax=Math.max(4,Math.ceil(largest/magnitude)*magnitude);
  const y=n=>T+ph-n/ymax*ph;
  const svg=sv('svg',{viewBox:`0 0 ${W} ${H}`,preserveAspectRatio:'none',role:'img','aria-label':'时间序列折线及散点'});
  for(let i=0;i<=4;i++){
    const val=ymax*i/4,yy=y(val);
    svg.append(sv('line',{x1:L,y1:yy,x2:W-R,y2:yy,stroke:'var(--line)','stroke-dasharray':i?'3 4':'none'}));
    svg.append(sv('text',{x:L-7,y:yy+3,'text-anchor':'end',fill:'var(--muted)','font-size':10},Number.isInteger(val)?String(val):val.toFixed(1)));
  }
  for(let i=0;i<=4;i++){
    const t=Math.round(min+(max-min)*i/4),xx=x(t);
    svg.append(sv('text',{x:xx,y:H-9,'text-anchor':i===0?'start':i===4?'end':'middle',fill:'var(--muted)','font-size':9},axisLabel(t,res)));
  }
  for(const s of defs){
    const rows=[...values.get(s.id).entries()].sort((a,b)=>a[0]-b[0]);
    let path='',previous=null;
    for(const [t,n] of rows){
      const connect=previous!==null&&nextBucket(previous,res)===t;
      path+=`${connect?'L':'M'}${x(t).toFixed(2)},${y(n).toFixed(2)} `;previous=t;
    }
    svg.append(sv('path',{d:path,stroke:s.color,'stroke-width':2,fill:'none','stroke-linejoin':'round','stroke-linecap':'round','vector-effect':'non-scaling-stroke'}));
    // Keep isolated points visible; dense series use smaller markers.
    if(rows.length<=3500){for(const [t,n] of rows)svg.append(sv('circle',{cx:x(t),cy:y(n),r:rows.length>1000?1.3:2.6,fill:s.color}));}
    else {const marks=rows.map(([t,n])=>`M${x(t).toFixed(2)},${y(n).toFixed(2)}h.01`).join(' ');svg.append(sv('path',{d:marks,stroke:s.color,'stroke-width':2,'stroke-linecap':'round',fill:'none'}));}
  }
  const cross=sv('line',{x1:L,y1:T,x2:L,y2:T+ph,stroke:'var(--muted)','stroke-dasharray':'4 3',visibility:'hidden'});svg.append(cross);
  const tip=el('div',undefined,'tooltip');tip.hidden=true;
  const times=[...new Set(points)].sort((a,b)=>a-b);
  function locate(event){
    const bounds=svg.getBoundingClientRect();const px=(event.clientX-bounds.left)/bounds.width*W;
    const at=min+(px-L)/pw*(max-min);let lo=0,hi=times.length-1;
    while(lo<hi){const m=(lo+hi)>>1;if(times[m]<at)lo=m+1;else hi=m;}
    let t=times[lo];if(lo>0&&Math.abs(times[lo-1]-at)<Math.abs(t-at))t=times[lo-1];
    const xx=x(t);cross.setAttribute('x1',xx);cross.setAttribute('x2',xx);cross.setAttribute('visibility','visible');
    tip.replaceChildren(el('b',res==='ms'?formatExactTime(t):(['day','week','month'].includes(res)?axisLabel(t,res,true)+' UTC':formatExactTime(t))+' · '+resolutionLabels[res]+'桶起点'));
    for(const s of defs){const n=values.get(s.id).get(t);if(n!==undefined){const row=el('div',`${s.label}  ${n.toLocaleString()} 次`);row.style.color=s.color;tip.append(row);}}
    tip.hidden=false;
    tip.style.left=`${Math.max(0,Math.min(wrap.clientWidth-tip.offsetWidth,xx/W*wrap.clientWidth+8))}px`;
    tip.style.top='6px';
  }
  svg.addEventListener('pointermove',locate);svg.addEventListener('pointerdown',locate);
  svg.addEventListener('pointerleave',()=>{tip.hidden=true;cross.setAttribute('visibility','hidden');});
  wrap.append(svg,tip);host.append(wrap);
}
showTrend=function(parent){
  const node=card('输入活动趋势');
  const controls=el('div',undefined,'trend-controls'),select=el('select');
  for(const [key,label] of Object.entries(resolutionLabels)){const option=el('option',label);option.value=key;select.append(option);}
  select.value=preciseResolution;select.onchange=()=>{preciseResolution=select.value;requestStats();};
  const focus=el('button',focusedDomain?'聚焦活动区间':'完整图表区间');focus.onclick=()=>{focusedDomain=!focusedDomain;renderInputStats();};
  focus.style.flex='none';controls.append(el('span','时间粒度','hint'),select,focus);node.append(controls);
  const defs=seriesDefs,values=seriesRows(),legend=el('div',undefined,'trend-legend');
  for(const s of defs){const btn=el('button',undefined,visibleSeries.has(s.id)?'':'off');const dot=el('span',undefined,'trend-dot');dot.style.background=s.color;btn.append(dot,el('span',s.label));btn.onclick=()=>{if(visibleSeries.has(s.id))visibleSeries.delete(s.id);else visibleSeries.add(s.id);renderInputStats();};legend.append(btn);}
  node.append(legend);
  const active=defs.filter(s=>visibleSeries.has(s.id));
  // Separate the mouse scale when enabled; avoid making sparse other series unreadable.
  const primary=active.filter(s=>s.id!=='mouse');
  const domain=active.flatMap(s=>[...values.get(s.id).keys()]);
  if(primary.length)renderPrecisePlot(node,primary,values,inputData.resolution,domain);
  if(active.some(s=>s.id==='mouse')){node.append(el('h2','鼠标 · 独立量程'));renderPrecisePlot(node,active.filter(s=>s.id==='mouse'),values,inputData.resolution,domain);}
  if(!active.length)node.append(el('p','请至少启用一个类别。','hint'));
  node.append(el('p',`当前粒度：${resolutionLabels[inputData.resolution]} · 断点不连接无记录区间。日/周/月按 UTC 分桶，时间明细按本地时区显示。`,'trend-note'));
  if(inputData.limited)node.append(el('p',`为控制查询量，图表仅展示 ${formatExactTime(inputData.trend_from_ms)} 之后的活动；上方汇总仍为完整选定范围。`,'trend-note'));
  if(Number(inputData.legacy_count)>0)node.append(el('p',`旧分钟统计共 ${Number(inputData.legacy_count).toLocaleString()} 次分类计数。秒和毫秒图不绘制这些旧记录，避免虚构时间。`,'trend-note'));
  parent.append(node);
};
function showRecentEvents(parent){
  const node=card('最近事件明细');
  const deviceFilter=el('select');
  for(const [id,label] of Object.entries(recentDeviceLabels)) deviceFilter.append(new Option(label,id));
  deviceFilter.value=recentDevice;
  deviceFilter.onchange=()=>{recentDevice=deviceFilter.value;requestStats();};
  const controls=el('div',undefined,'trend-controls');
  controls.append(el('span','按设备筛选原始事件','hint'),deviceFilter);
  node.append(controls,el('p','排行和趋势仍统计所选日期范围的全部设备。','trend-note'));
  const scroll=el('div',undefined,'event-scroll');const header=el('div',undefined,'event-row header');for(const h of ['时间（本地）','分类','事件','次数'])header.append(el('span',h));scroll.append(header);
  for(const row of inputData.recent||[]){const item=el('div',undefined,'event-row');const tm=el('span',formatExactTime(row.time_ms,row.precision_ms));const label=el('span',displayInputName(row),'event-label');label.title=`${row.source} · 精度 ${row.precision_ms} ms`;item.append(tm,el('span',categoryLabels[row.category]||row.category),label,el('span',Number(row.count).toLocaleString()));scroll.append(item);}
  if(!(inputData.recent||[]).length)scroll.append(el('p','没有记录','hint'));
  if(inputData.recent_truncated)scroll.append(el('p','仅展示当前设备分类最新 1,000 条事件；可缩短日期范围或导出 CSV。','hint'));
  node.append(scroll);parent.append(node);
}
const originalDetails=showDetails;
// Show every stored category, including categories added by future collectors.
const archiveLabels = {
  pointer_distance_mpt:'系统指针位移',scroll_distance_mpt:'连续滚动距离',
  scroll_distance_mline:'离散滚动行数',physical_distance_um:'校准物理距离',
  physical_distance_estimated_um:'估算物理距离',raw_distance_mcount:'原始 HID 距离',
  char_daily_lower:'小写字符（日聚合）',char_daily_upper:'大写字符（日聚合）',
  char_daily_digit:'数字（日聚合）',char_daily_symbol:'符号（日聚合）'
};
const categoryTitle = c => categoryLabels[c] || archiveLabels[c] || c;
function archiveValue(category, count) {
  const n = Number(count);
  const fmt = x => x.toLocaleString('zh-CN',{maximumFractionDigits:3});
  if (category.endsWith('_um')) return fmt(n/1000)+' mm';
  if (category.endsWith('_mpt')) return fmt(n/1000)+' pt';
  if (category.endsWith('_mline')) return fmt(n/1000)+' 行';
  if (category.endsWith('_mcount')) return fmt(n/1000)+' HID counts';
  return fmt(n)+' 次';
}
let selectedArchiveCategory='', archiveFilter='';
function showCompleteRankings(parent) {
  const rows = inputData.details || [];
  const grouped = new Map();
  for (const row of rows) {
    if (!grouped.has(row.category)) grouped.set(row.category, []);
    grouped.get(row.category).push(row);
  }
  const panel=card('完整分类排行 · 按名称与来源');
  const tools=el('div',undefined,'trend-controls');
  const selector=el('select'), search=el('input',undefined,'archive-search');
  search.type='search'; search.placeholder='搜索按键、名称、来源'; search.value=archiveFilter;
  selector.append(new Option('全部分类',''));
  for(const c of [...grouped.keys()].sort()) selector.append(new Option(categoryTitle(c),c));
  selector.value=grouped.has(selectedArchiveCategory)?selectedArchiveCategory:'';
  tools.append(selector,search);panel.append(tools);
  const results=el('div');panel.append(results);
  const render=()=>{
    results.replaceChildren();
    const q=search.value.trim().toLowerCase();
    for (const [category, entries] of grouped) {
      if(selector.value && category!==selector.value) continue;
      const matched=entries.filter(row=>[row.name,row.source,displayInputName(row),category,categoryTitle(category)].some(x=>String(x).toLowerCase().includes(q)));
      if(!matched.length) continue;
      const section=el('details'); section.open=!!selector.value||!!q;
      const total=entries.reduce((n,row)=>n+Number(row.count),0);
      section.append(el('summary',categoryTitle(category)+' · '+archiveValue(category,total)+' · '+entries.length+' 项'));
      const sorted=matched.slice().sort((a,b)=>Number(b.count)-Number(a.count)||String(a.name).localeCompare(String(b.name)));
      for(const row of sorted){
        const line=el('div',undefined,'db-row'), name=el('div',displayInputName(row));
        const meta=[row.name,row.source,row.records===undefined?'':row.records+' 条数据库记录',row.last_ms?formatExactTime(row.last_ms):''].filter(Boolean).join(' · ');
        name.append(el('div',meta,'detail-meta'));
        line.append(name,el('span',archiveValue(category,row.count)));section.append(line);
      }
      results.append(section);
    }
    if(!results.children.length)results.append(el('p','没有匹配记录；未观测到的按键不会补造历史数据。','hint'));
  };
  selector.onchange=()=>{selectedArchiveCategory=selector.value;render();};
  search.oninput=()=>{archiveFilter=search.value;render();};
  render();parent.append(panel);
}
showDetails=function(parent){
  showCharacterFrequency(parent,true);
  showPointerDistances(parent);
  showCompleteRankings(parent);
  showRecentEvents(parent);
};
const originalDB=showDatabase;
showDatabase=function(parent){originalDB(parent);for(const row of parent.querySelectorAll('.db-row')){const label=row.firstElementChild?.textContent;if(label==='存储粒度')row.lastElementChild.textContent='毫秒（旧记录为分钟）';if(label==='数据库结构版本')row.lastElementChild.textContent='3';if(label==='统计开始时间'&&inputData.started_ms)row.lastElementChild.textContent=formatExactTime(inputData.started_ms);}};
const originalRender=renderInputStats;
renderInputStats=function(){
  originalRender();
  if(!inputData||!['ready','pending'].includes(inputData.status))return;
  if(inputPage==='history')showRecentEvents($stats('inputDashboard'));
  if(['today','history','input'].includes(inputPage)){
    const note=$stats('statisticsNotice');
    note.textContent=`统计始于 ${formatExactTime(inputData.started_ms)}。新事件存储毫秒时间；旧分钟记录保留原始精度。剪贴板、手势、猫咪互动使用检测时间。${inputData.status==='pending'?' 当前仅显示已提交数据。':''}`;
  }
};
