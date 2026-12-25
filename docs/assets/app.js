(() => {
  'use strict';
  const $ = id => document.getElementById(id);
  function element(tag, cls, text) {
    const n = document.createElement(tag); if (cls) n.className = cls;
    if (text !== undefined && text !== null) n.textContent = text; return n;
  }
  function append(parent,...children){ for (const n of children) if (n) parent.append(n); return parent; }
  const fmt = n => new Intl.NumberFormat('ru-RU').format(n);
  const norm = s => String(s || '').toLocaleLowerCase('ru').replace(/ё/g,'е');
  let toastTimer;
  function toast(message){ const t=$('toast'); t.textContent=message; t.hidden=false; clearTimeout(toastTimer); toastTimer=setTimeout(()=>t.hidden=true,2300); }
  async function copy(text) {
    try { if (navigator.clipboard && window.isSecureContext) { await navigator.clipboard.writeText(text); toast('Скопировано'); return; } } catch (_) {}
    const input=element('textarea');input.value=text;input.style.position='fixed';input.style.opacity='0';input.style.pointerEvents='none';document.body.append(input);input.select();
    let ok=false;try{ok=document.execCommand('copy');}catch(_){} input.remove();toast(ok?'Скопировано':'Не удалось скопировать: выделите текст вручную');
  }
  function button(label, cls, handler){const b=element('button',cls,label);b.type='button';b.addEventListener('click',handler);return b;}
  function link(label,href,cls,external=false){const a=element('a',cls,label);a.href=href;if(external){a.target='_blank';a.rel='noopener';}return a;}
  const families={public:'Публичный Lua API',advanced:'Нативный API',discovered:'Исследуется',excluded:'Исключённые C++ символы',non_callable_data:'Данные движка'};
  const statusLabels={companion_experimental:'Экспериментальное дополнение',public_helper:'Публичный помощник',documented_source:'Документировано по исходнику',used_in_source:'Используется в BP-Lua',sdk_signature:'Сигнатура SDK',generated_signature:'Сгенерированная сигнатура',lua_alias_source:'Совместимый Lua-псевдоним',runtime_evidence:'Явный тестовый вызов',sdk_signature_unbound:'SDK: биндинг отсутствует',unverified_discovery:'Не подтверждено',unsupported_variadic:'Variadic ABI не поддерживается',excluded_cpp_special:'Специальный символ C++',data_not_function:'Не функция',research_internal:'Внутреннее исследование',abi_review_required:'ABI требует проверки'};
  const scopeMeta={actual_game:['В Xenus','game'],sandbox:['Песочница','sandbox'],native_test:['Mock ABI','mock']};
  function badges(e,compact=false){
    const out=[]; const scopes=e.scopes||[];
    for (const k of ['actual_game','sandbox','native_test']) if(scopes.includes(k))out.push(element('span','badge '+scopeMeta[k][1],scopeMeta[k][0]));
    if(e.abi_review)out.push(element('span','badge warning','ABI требует проверки'));
    if(!e.callable)out.push(element('span','badge research','Не вызывается'));
    else if(e.sdk_exact && (!compact || !out.length))out.push(element('span','badge sdk','SDK-сигнатура'));
    if(!out.length || !compact && e.status && !['sdk_signature','abi_review_required'].includes(e.status))out.push(element('span','badge source',statusLabels[e.status]||families[e.family]||'Исходник'));
    return out;
  }
  const examples=window.BP_LUA_EXAMPLES||{tutorials:[],modExamples:[]};
  const indexedExamples=new Map();
  function renderExample(x,group){
    const card=element('details','example-card'); card.id='example-'+x.id;card.dataset.difficulty=x.difficulty||'beginner';
    const level={beginner:'Начальный',intermediate:'Средний',advanced:'Продвинутый'}[card.dataset.difficulty];const header=element('summary','example-head');append(header,element('span','recipe-title',x.title),element('span','soft-pill level-'+card.dataset.difficulty,level));append(card,header);
    append(card,element('p','',x.goal),element('div','mini-label',x.scope));
    const dl=element('dl','example-facts');
    [['Где',x.where],['Как работает',x.flow],['Параметры',x.inputs],['Результат',x.result],['Ограничение',x.caveat]].forEach(([k,v])=>{const row=element('div','fact');append(row,element('dt','',k),element('dd','',v));append(dl,row);});append(card,dl);
    const cw=element('div','code-wrap');const ch=element('div','code-head');append(ch,element('span','',x.standalone?'main.lua · Lua 5.4.7':'Фрагмент исходника'),button(x.standalone?'Копировать код':'Копировать фрагмент','ghost-button',()=>copy(x.code)));append(cw,ch,element('pre','',x.code.trimEnd()));append(card,cw);
    if(x.source){const range=x.line_start===x.line_end?'L'+x.line_start:'L'+x.line_start+'-L'+x.line_end;append(card,link(x.source+':'+x.line_start+' ↗','https://github.com/WastyDWL/BP-LUA/blob/main/'+x.source+'#'+range,'source-link',true));}
    else append(card,element('p','mini-note','Самостоятельный учебный скрипт · проверка синтаксиса Lua 5.4.7 пройдена.'));
    x.api.forEach(n=>{if(!indexedExamples.has(n))indexedExamples.set(n,[]);indexedExamples.get(n).push(x);});
    $(group).append(card);
  }
  examples.tutorials.forEach(x=>renderExample(x,'tutorials'));examples.modExamples.forEach(x=>renderExample(x,'mod-examples'));
  function recipeFilter(selectId,group,countId){const sel=$(selectId);const apply=()=>{let n=0;for(const c of $(group).children){c.hidden=sel.value!=='all'&&sel.value!==c.dataset.difficulty;if(!c.hidden)n++;}$(countId).textContent=n+' из '+$(group).children.length+' примеров';};sel.addEventListener('change',apply);apply();return apply;}
  const filterTutorials=recipeFilter('tutorial-level','tutorials','tutorial-count'),filterSources=recipeFilter('source-level','mod-examples','source-count');
  let officialIndex=0;
  (window.BP_LUA_MODS||[]).forEach(m=>{
    const card=element('article','mod-card'),meta=element('div','mod-meta');if(m.experimental){meta.append(element('span','soft-pill warning','Экспериментальный комплект'));}else{append(meta,element('span','mod-index',String(++officialIndex).padStart(2,'0')),element('span','soft-pill','Официальный'));}
    append(card,meta,element('h3','',m.title),element('p','',m.summary),element('p','mod-controls',m.controls),element('p','mod-note',m.note));if(m.source){const a=element('a','text-link','Исходники комплекта ↗');a.href='https://github.com/WastyDWL/BP-LUA/tree/main/'+m.source;a.target='_blank';a.rel='noopener';card.append(a);} $(m.experimental?'experimental-mods':'official-mods').append(card);
  });
  const db=window.BP_LUA_WIKI;
  if(!db || !Array.isArray(db.entries)) { $('catalog-alert').hidden=false; $('result-count').textContent='Каталог недоступен'; return; }
  const all=db.entries;
  // Index once. Each query is only a linear scan of cached strings; render at most 12 rows.
  const index=all.map(e=>({e,text:norm([e.id,e.legacy,e.display,e.signature,e.cpp,e.description,e.category,e.hint,e.dll,(e.params||[]).map(p=>[p.name,p.cpp_type,p.sdk_name].join(' ')).join(' ')].join(' '))}));
  const byId=new Map(all.map(e=>[e.id,e]));
  const state={page:0,pageSize:12,selected:null,results:[],query:'',family:'all',category:'all',status:'all'};
  function statusMatch(e,s){
    if(s==='all')return true;
    if(scopeMeta[s])return(e.scopes||[]).includes(s);
    if(s==='sdk')return e.sdk_exact;
    if(s==='source')return ['public_helper','documented_source','used_in_source','lua_alias_source'].includes(e.status);
    if(s==='review')return e.abi_review;
    if(s==='unbound')return !e.callable;
    if(s==='unknown')return !(e.scopes||[]).length;
    return true;
  }
  function categories(){
    const pool=state.family==='all'?all:all.filter(x=>x.family===state.family);
    const names=[...new Set(pool.map(e=>e.category).filter(Boolean))].sort((a,b)=>a.localeCompare(b,'ru'));
    const select=$('api-category');select.replaceChildren();const defaultOption=element('option','','Все категории');defaultOption.value='all';select.append(defaultOption);
    for(const n of names){const o=element('option','',n);o.value=n;select.append(o);}
    if(!names.includes(state.category))state.category='all';select.value=state.category;
  }
  function filter(keepPage=false){
    const q=norm(state.query).trim().split(/\s+/).filter(Boolean);
    state.results=index.filter(({e,text})=>(state.family==='all'||e.family===state.family)&&(state.category==='all'||e.category===state.category)&&statusMatch(e,state.status)&&q.every(w=>text.includes(w))).map(x=>x.e);
    if(!keepPage)state.page=0;
    const pages=Math.max(1,Math.ceil(state.results.length/state.pageSize));state.page=Math.max(0,Math.min(state.page,pages-1));
    if(!state.results.some(e=>e.id===state.selected))state.selected=state.results[state.page*state.pageSize]?.id||null;
    renderList();renderDetail(state.selected?byId.get(state.selected):null);
  }
  function renderList(){
    const list=$('api-list');list.replaceChildren();$('result-count').textContent='Найдено: '+fmt(state.results.length)+' из '+fmt(all.length);
    const visible=state.results.slice(state.page*state.pageSize,(state.page+1)*state.pageSize);
    if(!visible.length)list.append(element('div','empty-results','Ничего не найдено. Попробуйте другое название или снимите фильтры.'));
    for(const e of visible){
      const row=button('','api-row'+(e.id===state.selected?' is-active':''),()=>select(e.id,true));row.dataset.id=e.id;row.setAttribute('aria-pressed',String(e.id===state.selected));
      append(row,element('span','api-row-name',e.id));const meta=element('span','api-row-meta');append(meta,element('span','',e.category||families[e.family]),...badges(e,true).slice(0,2));append(row,meta);list.append(row);
    }
    const pages=Math.max(1,Math.ceil(state.results.length/state.pageSize));$('page-label').textContent=(state.page+1)+' / '+pages;$('prev-page').disabled=state.page===0;$('next-page').disabled=state.page+1>=pages;
  }
  function meta(parent,title,value){if(!value)return;const row=element('div','meta-row');append(row,element('span','',title),element('span','',value));parent.append(row);}
  function renderDetail(e){
    const panel=$('api-detail');panel.replaceChildren();
    if(!e){const box=element('div','detail-placeholder');append(box,element('h3','','Нет результатов'),element('p','','Снимите ограничения или введите другое название.'));panel.append(box);return;}
    const title=element('div','detail-top');const titleText=element('div');append(titleText,element('div','eyebrow',families[e.family]||'BP-LUA'),element('h3','',e.id));append(title,titleText,button('↗','ghost-button',()=>copy(location.href.split('#')[0]+'#api/'+encodeURIComponent(e.id))));title.lastElementChild.title='Копировать ссылку на запись';title.lastElementChild.setAttribute('aria-label','Копировать ссылку на функцию');append(panel,title);
    const bd=element('div','detail-badges');append(bd,...badges(e));append(panel,bd);
    const sig=element('div','detail-signature');append(sig,element('pre','',e.signature||e.id));append(panel,sig);
    if(e.callable){const row=element('div','action-row');row.style.marginTop='9px';append(row,button('Копировать сигнатуру','outline-button',()=>copy(e.signature||e.id)));panel.append(row);}
    append(panel,element('p','detail-description',e.description));
    if(e.hint && (!e.scopes||!e.scopes.includes('actual_game')))meta(panel,'Буквальное имя',e.hint+' (перевод символа, не подтверждение поведения)');
    if(e.abi_review){const box=element('div','callout warning-box');append(box,element('strong','','ABI требует сверки'),element('p','','SDK PDB отличается от действующего Lua ABI. Прежде чем вызывать функцию, проверьте точную сборку игры и контракт.'));append(panel,box);}
    if(!e.callable){const box=element('div','callout');append(box,element('strong','','Только исследовательская запись'),element('p','','Это не доступная Lua-функция. Не вставляйте символ в скрипт как штатный вызов.'));append(panel,box);}
    if(e.family==='advanced' && !(e.scopes||[]).includes('actual_game')){const box=element('div','callout');append(box,element('strong','','Нативный API'),element('p','','Наличие биндинга и SDK-типов не означает проверку поведения в оригинальной игре. Вызывайте только при достоверно известных аргументах, на тестовой копии.'));append(panel,box);}
    const scopes=e.scopes||[];
    if(scopes.length){append(panel,element('h4','','Что подтверждено'));const p=element('p','mini-note',[
      scopes.includes('actual_game')?'Имя функции явно исполнялось в изолированной копии Xenus.':null,
      scopes.includes('sandbox')?'Имя функции явно исполнялось в песочнице без игрового мира.':null,
      scopes.includes('native_test')?'Проверка изолированного ABI использовала тестовые данные / mock, не оригинальный движок.':null
    ].filter(Boolean).join(' ')+' Это не проверка всех значений аргументов или всех сборок.');append(panel,p);}
    if((e.params||[]).length){append(panel,element('h4','','Параметры'));const table=element('table','params-table');const head=element('thead'),hr=element('tr');for(const text of ['Имя','Lua / тип','C++ / SDK'])hr.append(element('th','',text));head.append(hr);table.append(head);const tbody=element('tbody');for(const p of e.params){const tr=element('tr');append(tr,element('td','',p.name||'Уточняется'),element('td','',p.type||'—'),element('td','',[p.cpp_type,p.sdk_name&&p.sdk_name!==p.name?'SDK: '+p.sdk_name:''].filter(Boolean).join(' · ')||'—'));tbody.append(tr);}table.append(tbody);panel.append(table);}
    if(e.returns)meta(panel,'Результат',e.returns);
    if(e.legacy && e.legacy!==e.id)meta(panel,'Старое имя',e.legacy);
    if(e.dll)meta(panel,'Модуль DLL',e.dll);
    if(e.convention)meta(panel,'ABI',e.convention);
    if(e.cpp){append(panel,element('h4','','Исходная C++ сигнатура'));append(panel,element('p','mini-note',e.cpp));}
    if(e.sdk_exact)meta(panel,'SDK PDB',e.sdk_named?'Точная сигнатура и имена параметров':'Точная сигнатура; названия параметров уточняются');
    if(e.source){const sourceLink='https://github.com/WastyDWL/BP-LUA/blob/main/'+e.source.path+(e.source.line?'#L'+e.source.line:'');append(panel,element('h4','','Исходник BP-Lua'),link(e.source.path+(e.source.line?':'+e.source.line:'')+' ↗',sourceLink,'source-link',true));}
    const related=[...(indexedExamples.get(e.id)||[]),...(e.legacy&&e.legacy!==e.id?indexedExamples.get(e.legacy)||[]:[])];
    if(related.length){append(panel,element('h4','','Примеры использования'));const list=element('ul','related-list');for(const x of [...new Set(related)]){const li=element('li');append(li,link(x.title,'#example-'+x.id));list.append(li);}append(panel,list);}
    else if(e.family==='advanced' || !e.callable)append(panel,element('p','mini-note','Самостоятельный пример не приводится, если параметр или игровое поведение не подтверждены.'));
  }
  function select(id,scroll=false){state.selected=id;renderList();renderDetail(byId.get(id));history.replaceState(null,'','#api/'+encodeURIComponent(id));if(scroll&&matchMedia('(max-width:640px)').matches)$('api-detail').scrollIntoView({block:'start',behavior:matchMedia('(prefers-reduced-motion: reduce)').matches?'auto':'smooth'});}
  let inputTimer;
  $('api-search').addEventListener('input',event=>{if(activePage!=='api'){history.pushState(null,'','#api');Object.assign(state,{family:'all',category:'all',status:'all'});$('api-family').value='all';$('api-status').value='all';categories();showPage('api');}state.query=event.target.value;clearTimeout(inputTimer);inputTimer=setTimeout(()=>filter(),100);});
  $('api-family').addEventListener('change',event=>{state.family=event.target.value;categories();filter();});
  $('api-category').addEventListener('change',event=>{state.category=event.target.value;filter();});
  $('api-status').addEventListener('change',event=>{state.status=event.target.value;filter();});
  $('reset-filters').addEventListener('click',()=>{clearTimeout(inputTimer);Object.assign(state,{query:'',family:'all',category:'all',status:'all',page:0,selected:null});$('api-search').value='';$('api-family').value='all';$('api-status').value='all';categories();filter();});
  function turnPage(amount){state.page+=amount;state.selected=state.results[state.page*state.pageSize]?.id||null;renderList();renderDetail(byId.get(state.selected));}
  $('prev-page').addEventListener('click',()=>turnPage(-1));$('next-page').addEventListener('click',()=>turnPage(1));
  document.addEventListener('keydown',e=>{if(e.key==='/'&&!e.ctrlKey&&!e.metaKey&&!e.altKey&&!['INPUT','TEXTAREA','SELECT'].includes(document.activeElement?.tagName)){e.preventDefault();$('api-search').focus();}});
  function readHash(){const prefix='#api/';if(!location.hash.startsWith(prefix))return false;let id;try{id=decodeURIComponent(location.hash.slice(prefix.length));}catch(_){return false;}if(!byId.has(id))return false;Object.assign(state,{query:'',family:'all',category:'all',status:'all',page:Math.floor(all.findIndex(e=>e.id===id)/state.pageSize),selected:id});$('api-search').value='';$('api-family').value='all';$('api-status').value='all';categories();filter(true);$('api').scrollIntoView();return true;}
  const pages=['top','start','lifecycle','api','examples','cinematics','texture-layers','mod-sources','mods','faq'];
  let activePage='top';
  const search=$('api-search').closest('label');$('global-search').append(search);
  function showPage(id){activePage=id;for(const key of pages)$(key).hidden=key!==id;document.querySelectorAll('#sidebar nav a').forEach(a=>{const h=a.getAttribute('href');const active=h===location.hash||h==='#'+id&&(!location.hash||location.hash.startsWith('#example-')||location.hash.startsWith('#api/'));a.classList.toggle('nav-active',active);if(active)a.setAttribute('aria-current','page');else a.removeAttribute('aria-current');});$('sidebar').classList.remove('open');$('nav-toggle').setAttribute('aria-expanded','false');window.scrollTo(0,0);}
  $('nav-toggle').addEventListener('click',()=>{const open=$('sidebar').classList.toggle('open');$('nav-toggle').setAttribute('aria-expanded',String(open));});
  for(const name of [...new Set(all.map(e=>e.category).filter(Boolean))].sort((a,b)=>a.localeCompare(b,'ru')))$('category-nav').append(link(name,'#api-category/'+encodeURIComponent(name)));
  function route(){const hash=location.hash||'#top';if(hash.startsWith('#api/')){showPage('api');readHash();return;}if(hash.startsWith('#api-family/')||hash.startsWith('#api-category/')){showPage('api');const isFamily=hash.startsWith('#api-family/');let value;try{value=decodeURIComponent(hash.slice(hash.indexOf('/')+1));}catch(_){return;}Object.assign(state,{query:'',family:isFamily?value:'all',category:isFamily?'all':value,status:'all',selected:null,page:0});$('api-search').value='';$('api-family').value=state.family;$('api-status').value='all';categories();filter();return;}if(hash.startsWith('#example-')){const target=$(hash.slice(1));if(target){const section=target.closest('section').id;if(section==='examples'){$('tutorial-level').value='all';filterTutorials();}else{$('source-level').value='all';filterSources();}showPage(section);target.open=true;target.scrollIntoView({block:'start'});return;}}const id=hash.slice(1);showPage(pages.includes(id)?id:'top');if(id==='api'){Object.assign(state,{query:'',family:'all',category:'all',status:'all',selected:null,page:0});$('api-search').value='';$('api-family').value='all';$('api-status').value='all';categories();filter();}}
  window.addEventListener('hashchange',route);
  categories();filter();route();
})();
