'use strict';
let dailyRewardCache = [];
let dailyRewardLimit = '30';
let dailyRewardDate = '';
function dailyRewardRows() {
  const map=new Map();
  for(const row of dailyRewardCache){
    if(!/^\d{4}-\d{2}-\d{2}$/.test(row.day))continue;
    const keys=Math.max(0,Math.floor(Number(row.key_count)||0));
    map.set(row.day,{day:row.day,key_count:keys,fish_count:Math.floor(keys/FISH_PER)});
  }
  for(const [day,fields] of Object.entries(data?.days||{})){
    if(!/^\d{4}-\d{2}-\d{2}$/.test(day))continue;
    const keys=Math.max(map.get(day)?.key_count||0,Math.floor(Number(fields.keys)||0),0);
    map.set(day,{day,key_count:keys,fish_count:Math.floor(keys/FISH_PER)});
  }
  return [...map.values()].sort((a,b)=>b.day.localeCompare(a.day));
}
function rewardYesterday(){const d=new Date();d.setDate(d.getDate()-1);return dayKey(d);}
function makeFishHistory(){
  const records=dailyRewardRows(), today=dayKey(new Date()), yesterday=rewardYesterday();
  const record=day=>records.find(r=>r.day===day);
  const node=card('小鱼干日记');
  const summary=el('div',undefined,'fish-history-summary');
  for(const [label,value] of [['今日',record(today)?.fish_count??0],['昨日',record(yesterday)?.fish_count??null],['累计（已保留记录）',records.reduce((n,r)=>n+r.fish_count,0)]]){
    const tile=el('div');tile.append(el('div',label,'hint'),el('strong',value===null?'—':value.toLocaleString()+' 条'));summary.append(tile);
  }
  node.append(summary);
  const controls=el('div',undefined,'fish-history-filter');
  const select=el('select');
  for(const [value,label] of [['7','最近 7 天'],['30','最近 30 天'],['all','全部记录'],['date','指定日期']]){
    const opt=el('option',label);opt.value=value;select.append(opt);
  }
  select.value=dailyRewardLimit;
  select.onchange=()=>{dailyRewardLimit=select.value;refreshFishHistory();};
  controls.append(select);
  if(dailyRewardLimit==='date'){
    const date=el('input');date.type='date';date.value=dailyRewardDate||yesterday;
    date.onchange=()=>{dailyRewardDate=date.value;refreshFishHistory();};controls.append(date);
  }
  node.append(controls);
  let filtered=records;
  if(dailyRewardLimit==='date') filtered=records.filter(r=>r.day===(dailyRewardDate||yesterday));
  else if(dailyRewardLimit!=='all'){
    const start=new Date();start.setDate(start.getDate()-Number(dailyRewardLimit)+1);
    filtered=records.filter(r=>r.day>=dayKey(start)&&r.day<=today);
  }
  const table=el('table',undefined,'fish-history-table');
  const head=el('tr');for(const title of ['日期','按键','小鱼干','距下一条'])head.append(el('th',title));
  const thead=el('thead');thead.append(head);table.append(thead);
  const body=el('tbody');
  for(const r of filtered){
    const tr=el('tr');
    for(const value of [r.day+(r.day===today?' · 今天':r.day===yesterday?' · 昨天':''),r.key_count.toLocaleString(),r.fish_count.toLocaleString()+' 条',(FISH_PER-r.key_count%FISH_PER).toLocaleString()+' 下'])tr.append(el('td',value));
    body.append(tr);
  }
  table.append(body);node.append(table);
  if(!filtered.length)node.append(el('p','该日期范围没有保留的记忆记录。','hint'));
  node.append(el('p','每天独立计算，每 300 下获得一条；累计不随跨日清零。没有记录的日期不伪造为 0。','hint'));
  return node;
}
function refreshFishHistory(){
  const old=$stats('dailyFishToday');
  const grid=$stats('grid');
  if(grid){const node=makeFishHistory();node.id='dailyFishToday';if(old)old.replaceWith(node);else grid.after(node);}
  if(inputPage==='history'){
    const host=$stats('inputDashboard'), previous=$stats('dailyFishHistory');
    if(host){const node=makeFishHistory();node.id='dailyFishHistory';if(previous)previous.replaceWith(node);else host.append(node);}
  }
}
const fishPreviousMemory=window.initStats;
window.initStats=mem=>{fishPreviousMemory(mem);refreshFishHistory();};
window.initDailyRewards=rows=>{
  if(Array.isArray(rows))dailyRewardCache=rows;
  refreshFishHistory();
  if(inputPage==='achievements')renderAchievements();
};
const fishPreviousRender=renderInputStats;
renderInputStats=function(){fishPreviousRender();refreshFishHistory();};
refreshFishHistory();
