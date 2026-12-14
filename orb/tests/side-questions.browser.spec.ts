import {eventPage} from "./eventPageFixture";
import {test,expect} from '@playwright/test';
test.use({browserName:'webkit',viewport:{width:1440,height:900}});
test('side conversation stays separate while the agent works',async({page})=>{
 await mockAgent(page,'The implementation is pushed. **CI is still running.** No current test failure is recorded.');
 await page.goto('/tests/side-questions.html');
 await page.getByPlaceholder('Send follow-up').fill('/btw What is left?');
 await page.getByTitle('Ask side question',{exact:true}).click();
 await expect(page.getByText('CI is still running.',{exact:false})).toBeVisible();
 await expect(page.getByText('Agent is working')).toBeVisible();
 await page.getByPlaceholder('Send follow-up').fill('Keep this draft');
 await page.getByText('Use in agent draft ↗').click();
 await expect(page.getByPlaceholder('Send follow-up')).toHaveValue(/Keep this draft\n\nAbout this side question/);
 await page.getByPlaceholder('Ask a side question…').fill('Keep this side draft');
 await expect(page.getByPlaceholder('Ask a side question…')).toHaveCSS('resize','none');
 await expect(page.locator('.btw-sidebar .btw-panel')).toBeVisible();
 await expect(page.locator('main .btw-panel')).toHaveCount(0);
 await expect(page.getByLabel('Move side question to right panel')).toHaveCount(0);
 await expect(page.getByLabel('Move side question below conversation')).toHaveCount(0);
 await expect(page.getByPlaceholder('Ask a side question…')).toHaveValue('Keep this side draft');
 await page.getByRole('button',{name:'Files',exact:true}).click();
 await expect(page.locator('.btw-sidebar')).not.toBeVisible();
 await page.getByRole('button',{name:'Side question',exact:true}).click();
 await expect(page.locator('.btw-sidebar .btw-panel')).toBeVisible();
 await expect(page.getByPlaceholder('Ask a side question…')).toHaveValue('Keep this side draft');
 await page.getByText('CI is still running.',{exact:true}).dblclick({position:{x:5,y:8}});
 expect(await page.evaluate(()=>window.getSelection()?.toString().trim().length)).toBeGreaterThan(0);
 await page.locator('.btw-sidebar .user').dblclick();
 await expect(page.getByLabel('Edit prompt text')).toHaveValue('What is left?');
 await page.getByLabel('Edit prompt text').press('Escape');
 await expect(page.getByLabel('Edit prompt text')).toHaveCount(0);
 await expect(page.locator('.btw-sidebar .btw-panel')).toBeVisible();
 const fields=await page.locator('.composer textarea').evaluateAll(els=>els.map(el=>{const css=getComputedStyle(el);return {lineHeight:css.lineHeight,paddingTop:css.paddingTop,paddingBottom:css.paddingBottom};}));
 expect(fields[0]).toEqual(fields[1]);
 const sidebar=page.locator('.btw-sidebar');
 const before=(await sidebar.boundingBox())!;
 const divider=await page.getByRole('separator',{name:'Resize side question panel'}).boundingBox();
 await page.mouse.move(divider!.x+4,divider!.y+100);
 await page.mouse.down(); await page.mouse.move(divider!.x-76,divider!.y+100); await page.mouse.up();
 expect((await sidebar.boundingBox())!.width).toBeGreaterThan(before.width+50);
 const resized=(await sidebar.boundingBox())!.width;
 await page.reload();
 await expect(page.locator('.btw-sidebar .btw-panel')).toBeVisible();
 await expect(page.getByText('CI is still running.',{exact:false})).toBeVisible();
 await expect(page.getByPlaceholder('Ask a side question…')).toHaveValue('Keep this side draft');
 expect(Math.abs((await sidebar.boundingBox())!.width-resized)).toBeLessThan(2);
 await page.screenshot({path:'/tmp/orb-btw-sidebar.png'});
 await expect(page.locator('.btw-sidebar .btw-actions')).not.toBeVisible();
 await page.keyboard.press('Escape');
 await expect(page.locator('.btw-sidebar')).not.toBeVisible();
 await page.getByRole('button',{name:'Side question',exact:true}).click();
 await expect(page.getByPlaceholder('Ask a side question…')).toHaveValue('Keep this side draft');
 await page.screenshot({path:'/tmp/orb-btw-desktop.png'});
 await page.setViewportSize({width:390,height:844});
 expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true);
 await page.screenshot({path:'/tmp/orb-btw-mobile.png'});
 await page.evaluate(()=>document.documentElement.dataset.theme='light');
 const contrast=await page.locator('.btw-panel').evaluate(el=>({fg:getComputedStyle(el).color,bg:getComputedStyle(el).backgroundColor}));
 expect(contrast.fg).not.toBe(contrast.bg);
 await page.screenshot({path:'/tmp/orb-btw-light.png'});
 await page.getByLabel('Close side questions').click();
 await expect(page.getByLabel('Side questions',{exact:true})).not.toBeVisible();
 await page.getByRole('button',{name:'Side question',exact:true}).click();
 await expect(page.getByText('CI is still running.',{exact:false})).toBeVisible();
});

test('drops images and documents into either composer and sends them only to btw',async({page})=>{
 const requests=await mockAgent(page,'Received attachments.');
 await page.goto('/tests/side-questions.html');
 for(const side of [false,true]){
  if(side&&!await page.locator('.btw-sidebar').isVisible())await page.getByRole('button',{name:'Side question',exact:true}).click();
  await page.getByPlaceholder(side?'Ask a side question…':'Send follow-up').fill(side?'Describe these files':'/btw Describe these files');
  const input=page.getByPlaceholder(side?'Ask a side question…':'Ask without interrupting…');
  const composer=input.locator('..').locator('..');
  await composer.evaluate(el=>{
   const transfer=new DataTransfer();
   transfer.items.add(new File(['hello world'],'notes.md',{type:'text/markdown'}));
   const png=Uint8Array.from(atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aP9sAAAAASUVORK5CYII='),c=>c.charCodeAt(0));
   transfer.items.add(new File([png],'pixel.png',{type:'image/png'}));
   el.dispatchEvent(new DragEvent('drop',{bubbles:true,cancelable:true,dataTransfer:transfer}));
  });
  await expect(composer.locator('.composer-image')).toHaveCount(1);
  await expect(input).toHaveValue(/notes.md/);
  await composer.locator('.send:not(.stop)').click();
  await expect.poll(()=>requests.length).toBe(side?2:1);
  expect(requests.at(-1)).toContain('Attachment: /uploads/');
  await expect(page.getByText('Received attachments.').first()).toBeVisible();
 }
 await page.keyboard.press('Escape');
 await expect(page.locator('.btw-sidebar')).not.toBeVisible();
 await expect(page.locator('.btw-reopen')).toHaveCount(0);
});

async function mockAgent(page:import('@playwright/test').Page,answer:string){
 const requests:string[]=[];const events:any[]=[];
 const mission=(id:string)=>({id,status:id==='browser-fixture'?'active':'awaiting_user',title:'Fixture',history:[],tags:[],created_at:'',updated_at:''});
 await page.route('**/api/**',async route=>{
  const path=new URL(route.request().url()).pathname;
  if(path==='/api/uploads'){const b=route.request().postDataJSON();return route.fulfill({json:{path:'/uploads/11111111-2222-4333-8444-555555555555/'+b.name,name:b.name,size:11}});}
  if(path.endsWith('/btw/agent')){requests.push(route.request().postDataJSON().side_question);events.push({id:events.length+1,sequence:events.length+1,event_type:'assistant_message',content:answer,timestamp:''});return route.fulfill({json:mission('side-child')});}
  if(path==='/api/control/message'){const b=route.request().postDataJSON();expect(b.mission_id).toBe('side-child');requests.push(b.content);events.push({id:events.length+1,sequence:events.length+1,event_type:'assistant_message',content:answer,timestamp:''});return route.fulfill({json:{id:route.request().postDataJSON().client_message_id,queued:false}});}
  if(path.endsWith('/events'))return route.fulfill(eventPage(route,events));
  if(path.includes('/missions/'))return route.fulfill({json:mission(path.split('/').at(-1)!)});
  return route.fulfill({json:[]});
 });
 return requests;
}

test('editing a long side question preserves text geometry and contains its toolbar',async({page})=>{
 await mockAgent(page,'Answer.');
 await page.goto('/tests/side-questions.html');
 const question='Voici un long message avec des détails et plusieurs lignes pour vérifier la stabilité du champ. '.repeat(28);
 await page.getByPlaceholder('Send follow-up').fill('/btw '+question);
 await page.getByTitle('Ask side question',{exact:true}).click();
 await expect(page.getByText('Answer.',{exact:true})).toBeVisible();
 const bubble=page.locator('.btw-thread .user').last();
 await bubble.scrollIntoViewIfNeeded();
 const before=await bubble.evaluate(el=>{const r=el.getBoundingClientRect(),s=getComputedStyle(el);return {height:r.height,width:r.width,font:s.fontSize,line:s.lineHeight,padding:s.paddingRight};});
 await bubble.getByRole('button',{name:'Edit prompt',exact:true}).click();
 const editor=page.getByRole('textbox',{name:'Edit prompt text'});
 await expect(editor).toHaveValue(question.trim());
 const after=await bubble.evaluate(el=>{const r=el.getBoundingClientRect(),s=getComputedStyle(el.querySelector('textarea')!);return {height:r.height,width:r.width,font:s.fontSize,line:s.lineHeight,padding:getComputedStyle(el).paddingRight};});
 const toolbar=await bubble.locator('.prompt-editor-actions').evaluate(el=>({height:el.getBoundingClientRect().height,margin:parseFloat(getComputedStyle(el).marginTop),bottom:el.getBoundingClientRect().bottom}));
 // The compact editor adds 16px vertical padding; the saved text height prevents a collapse.
 expect(after.height-before.height-toolbar.height-toolbar.margin).toBeGreaterThanOrEqual(0);
 expect(after.height-before.height-toolbar.height-toolbar.margin).toBeLessThanOrEqual(18);
 const bounds=(await bubble.boundingBox())!;
 expect(toolbar.bottom).toBeLessThanOrEqual(bounds.y+bounds.height);
 expect(after.width).toBe(before.width);expect(after.font).toBe(before.font);expect(after.line).toBe(before.line);expect(after.padding).toBe("12px");
 await editor.press('Escape');
 expect(Math.abs((await bubble.boundingBox())!.height-before.height)).toBeLessThanOrEqual(2);
});

test('resizing the side panel keeps the visible conversation paragraph anchored',async({page})=>{
 await page.goto('/tests/side-questions.html');
 await page.getByRole('button',{name:'Side question',exact:true}).click();
 await page.evaluate(()=>{
  const main=document.querySelector('main')!;main.classList.add('scroll');
  Object.assign(main.style,{height:'500px',overflow:'auto',display:'block'});
  const content=document.createElement('div');content.className='agent-turn';
  for(let i=0;i<60;i++){const p=document.createElement('p');p.id='anchor-'+i;p.textContent=('Paragraph '+i+' with enough text to wrap when the conversation width changes. ').repeat(4);content.append(p);}
  main.prepend(content);
 });
 await page.locator('#anchor-20').scrollIntoViewIfNeeded();
 await page.evaluate(()=>{const main=document.querySelector('main')!;main.scrollTop+=document.querySelector('#anchor-20')!.getBoundingClientRect().top-main.getBoundingClientRect().top;});
 const before=await page.locator('#anchor-20').evaluate(el=>el.getBoundingClientRect().top);
 const divider=(await page.getByRole('separator',{name:'Resize side question panel'}).boundingBox())!;
 await page.mouse.move(divider.x+4,divider.y+150);await page.mouse.down();await page.mouse.move(divider.x-100,divider.y+150,{steps:8});await page.mouse.up();
 await expect.poll(async()=>Math.abs(await page.locator('#anchor-20').evaluate(el=>el.getBoundingClientRect().top)-before)).toBeLessThan(2);
 await expect(page.locator('main')).not.toHaveAttribute('data-panel-resizing','true');
});

test('side question toggles and focuses with Meta+K (and Meta+Shift+J) and shares expand/restore shortcuts with Files',async({page})=>{
 await page.goto('/tests/side-questions.html');
 const isMac = await page.evaluate(() => /mac|iphone|ipad|ipod/i.test(navigator.platform));
 const btwChord = isMac ? 'Meta+k' : 'Control+k';
 const legacyChord = isMac ? 'Meta+Shift+j' : 'Control+Shift+j';
 const expandChord = isMac ? 'Meta+\\' : 'Control+\\';

 await page.keyboard.press(btwChord);
 await expect(page.locator('.btw-sidebar')).toBeVisible();
 await expect(page.getByPlaceholder('Ask a side question…')).toBeFocused();

 // When focus moves away from the side composer, Meta+K brings focus back instead of closing; pressing again closes.
 await page.getByPlaceholder('Send follow-up').focus();
 await page.keyboard.press(btwChord);
 await expect(page.locator('.btw-sidebar')).toBeVisible();
 await expect(page.getByPlaceholder('Ask a side question…')).toBeFocused();
 await page.keyboard.press(btwChord);
 await expect(page.locator('.btw-sidebar')).not.toBeVisible();

 // Legacy Meta+Shift+J still toggles too.
 await page.keyboard.press(legacyChord);
 await expect(page.locator('.btw-sidebar')).toBeVisible();
 await page.keyboard.press(expandChord);
 await expect(page.locator('.btw-sidebar')).toHaveClass(/maximized/);
 const panelTop=await page.locator('.btw-sidebar').evaluate(el=>el.getBoundingClientRect().top);
 await expect.poll(()=>page.locator('.btw-sidebar .btw-panel').evaluate(el=>el.getBoundingClientRect().top)).toBe(panelTop);
 await expect(page.locator('main')).not.toBeVisible();
 await expect(page.locator('.btw-sidebar')).toBeVisible();
 await page.keyboard.press('Escape');
 await expect(page.locator('main')).toBeVisible();
 await expect(page.locator('.btw-sidebar')).toBeVisible();
});

test('side answer shows the final message and folds progress narration',async({page})=>{
 const mission=(id:string)=>({id,status:id==='browser-fixture'?'active':'awaiting_user',title:'Fixture',history:[],tags:[],created_at:'',updated_at:''});
 const events:any[]=[];
 await page.route('**/api/**',async route=>{
  const path=new URL(route.request().url()).pathname;
  if(path.endsWith('/btw/agent')){
   events.push(
    {id:1,sequence:1,event_type:'assistant_message_canonical',content:"Je vais lire le skill `research-boss`.",timestamp:'',metadata:{bubble_id:'antigravity:c:j:1',canonical_from:'text_op',revision:1}},
    {id:2,sequence:2,event_type:'assistant_message_canonical',content:'Inspectons les événements.',timestamp:'',metadata:{bubble_id:'antigravity:c:j:2',canonical_from:'text_op',revision:1}},
    {id:3,sequence:3,event_type:'assistant_message',content:"Voici l'analyse sur pièces : tout est câblé.",timestamp:''});
   return route.fulfill({json:mission('side-child')});
  }
  if(path.endsWith('/events'))return route.fulfill(eventPage(route,events));
  if(path.includes('/missions/'))return route.fulfill({json:mission(path.split('/').at(-1)!)});
  return route.fulfill({json:[]});
 });
 await page.goto('/tests/side-questions.html');
 await page.getByPlaceholder('Send follow-up').fill('/btw analyse la campagne');
 await page.getByTitle('Ask side question',{exact:true}).click();
 const turn=page.locator('.btw-thread article').last();
 await expect(turn.getByText("Voici l'analyse sur pièces",{exact:false})).toBeVisible();
 const fold=turn.locator('details.btw-narration');
 await expect(fold.locator('summary')).toHaveText('2 progress updates');
 await expect(fold.getByText('Inspectons les événements.')).toBeHidden();
 await expect(turn.locator('.md').last()).not.toContainText('Inspectons');
 await fold.locator('summary').click();
 await expect(fold.getByText('Inspectons les événements.')).toBeVisible();
});

// /btw b6cf85d2 (2026-10-24): a network stall aborted the follow-up's first
// request and the question never reached Core. It must resend on its own.
async function mockFlakyFollowUp(page:import('@playwright/test').Page,failures:number){
 const ids:string[]=[];const events:any[]=[];let failed=0;
 const mission=(id:string)=>({id,status:id==='browser-fixture'?'active':'completed',title:'Fixture',history:[],tags:id==='side-child'?['btw-parent:browser-fixture']:[],created_at:'',updated_at:''});
 await page.route('**/api/**',async route=>{
  const path=new URL(route.request().url()).pathname;
  if(path.endsWith('/btw/agent')){events.push({id:events.length+1,sequence:events.length+1,event_type:'assistant_message',content:'First answer.',timestamp:''});return route.fulfill({json:mission('side-child')});}
  if(path==='/api/control/message'){
   ids.push(route.request().postDataJSON().client_message_id);
   if(failed++<failures)return route.abort('timedout');
   events.push({id:events.length+1,sequence:events.length+1,event_type:'user_message',content:'Current request:\nSecond?',timestamp:''},{id:events.length+2,sequence:events.length+2,event_type:'assistant_message',content:'Second answer.',timestamp:''});
   return route.fulfill({json:{id:route.request().postDataJSON().client_message_id,queued:false}});
  }
  if(path.endsWith('/events'))return route.fulfill(eventPage(route,events));
  if(path.includes('/missions/'))return route.fulfill({json:mission(path.split('/').at(-1)!)});
  return route.fulfill({json:[]});
 });
 return ids;
}
async function askTwice(page:import('@playwright/test').Page){
 await page.goto('/tests/side-questions.html');
 await page.getByPlaceholder('Send follow-up').fill('/btw First?');
 await page.getByTitle('Ask side question',{exact:true}).click();
 await expect(page.getByText('First answer.',{exact:true})).toBeVisible();
 await page.getByPlaceholder('Ask a side question…').fill('Second?');
 await page.getByPlaceholder('Ask a side question…').press('Enter');
}
test('a follow-up to a completed side agent resends under one id after an aborted request',async({page})=>{
 const ids=await mockFlakyFollowUp(page,2);
 await askTwice(page);
 await expect(page.getByText('Connection interrupted — retrying…')).toBeVisible();
 await expect(page.getByText('Second answer.',{exact:true})).toBeVisible({timeout:15000});
 expect(ids).toHaveLength(3);expect(new Set(ids).size).toBe(1);
 await expect(page.getByText('Question not sent')).toHaveCount(0);
});
test('a follow-up that never reaches Core stays as a not-sent bubble whose Retry reuses its id',async({page})=>{
 test.setTimeout(90_000);
 const ids=await mockFlakyFollowUp(page,6);
 await askTwice(page);
 await expect(page.getByText('Question not sent')).toBeVisible({timeout:45000});
 await expect(page.locator('.btw-thread .user').last()).toContainText('Second?');
 await page.getByRole('button',{name:'Retry'}).click();
 await expect(page.getByText('Second answer.',{exact:true})).toBeVisible({timeout:15000});
 expect(new Set(ids).size).toBe(1);
});

test('expanding and shrinking the /btw composer recomputes --btw-dock-height without cutting the thread',async({page})=>{
 const longAnswer=Array.from({length:28},(_,i)=>`Paragraph ${i+1}: verified leaf shard and prefix checks without regressions.`).join('\n\n')+'\n\nFINAL UNMASKED SIDE LINE';
 await mockAgent(page,longAnswer);
 await page.goto('/tests/side-questions.html');
 await page.getByPlaceholder('Send follow-up').fill('/btw Check campaign status');
 await page.getByTitle('Ask side question',{exact:true}).click();
 const thread=page.locator('.btw-sidebar .btw-thread');
 const input=page.getByPlaceholder('Ask a side question…');
 await expect(thread).toContainText('FINAL UNMASKED SIDE LINE');

 const metrics=()=>page.locator('.btw-sidebar .btw-panel').evaluate(panel=>{
  const d=panel.querySelector<HTMLElement>('.btw-composer-dock')!;
  const t=panel.querySelector<HTMLElement>('.btw-thread')!;
  return {
   dockHeight:d.getBoundingClientRect().height,
   dockVar:parseFloat(panel.style.getPropertyValue('--btw-dock-height')||'0'),
   scrollGap:t.scrollHeight-t.scrollTop-t.clientHeight,
   lastLineBottom:t.querySelector('article:last-of-type')!.getBoundingClientRect().bottom,
   dockTop:d.getBoundingClientRect().top,
  };
 });

 await expect.poll(async()=>(await metrics()).dockVar).toBeGreaterThan(60);
 const compact=await metrics();
 expect(Math.abs(compact.dockVar-compact.dockHeight)).toBeLessThanOrEqual(1);
 expect(compact.scrollGap).toBeLessThan(2);
 expect(compact.lastLineBottom).toBeLessThanOrEqual(compact.dockTop+4);

 // Expand composer to its max multi-line height (220px textarea).
 await input.fill(Array.from({length:16},(_,i)=>`Expanded draft line ${i+1}`).join('\n'));
 await expect.poll(async()=>(await metrics()).dockVar).toBeGreaterThan(compact.dockVar+150);
 const expanded=await metrics();
 expect(Math.abs(expanded.dockVar-expanded.dockHeight)).toBeLessThanOrEqual(1);
 // Pinned thread settles to the taller dock padding so the last line stays above the expanded composer.
 expect(expanded.scrollGap).toBeLessThan(2);
 expect(expanded.lastLineBottom).toBeLessThanOrEqual(expanded.dockTop+4);

 // Shrink back to empty single-line: dock height and --btw-dock-height must drop back immediately (no min-height ratchet).
 await input.fill('');
 await expect.poll(async()=>Math.abs((await metrics()).dockVar-compact.dockVar)).toBeLessThanOrEqual(2);
 const shrunk=await metrics();
 expect(Math.abs(shrunk.dockHeight-compact.dockHeight)).toBeLessThanOrEqual(2);
 expect(shrunk.scrollGap).toBeLessThan(2);

 // Sending a multi-line follow-up also collapses the dock cleanly and leaves no stale cut after hiding/re-showing.
 await input.fill(Array.from({length:10},(_,i)=>`Follow-up line ${i+1}`).join('\n'));
 await expect.poll(async()=>(await metrics()).dockVar).toBeGreaterThan(compact.dockVar+120);
 await input.press('Enter');
 await expect(page.locator('.btw-sidebar [data-side-turn]')).toHaveCount(2);
 await expect.poll(async()=>Math.abs((await metrics()).dockVar-compact.dockVar)).toBeLessThanOrEqual(2);
 await page.getByRole('button',{name:'Files',exact:true}).click();
 await expect(page.locator('.btw-sidebar')).not.toBeVisible();
 await page.getByRole('button',{name:'Side question',exact:true}).click();
 await expect(page.locator('.btw-sidebar .btw-panel')).toBeVisible();
 const reopened=await metrics();
 expect(Math.abs(reopened.dockVar-compact.dockVar)).toBeLessThanOrEqual(2);
 expect(Math.abs(reopened.dockHeight-compact.dockHeight)).toBeLessThanOrEqual(2);
});

test('/btw thread wraps long unbroken tokens and keeps wide code blocks, tables, and inline math from horizontally scrolling the thread',async({page})=>{
 const unbrokenToken='antigravity_projected_verity_core_wave8_r16k_stage5_closer_rehearsal_receipt_ccf4bcda321e56eaa3ea264ffe6e741a';
 const longPath='packages/verity_evm/VerityEvm/Proofs/Depth0FrameOpen/WkHostPayloadHeaders_WkBlockAuxLeaves_SoundnessRehearsal.lean';
 const wideInlineMath='$' + Array.from({length:24},(_,i)=>`x_{${i+1}} + y_{${i+1}}`).join(' + ') + ' = z_{\\text{tail}}$';
 const answer=[
  `Confirmed pointer \`${unbrokenToken}\` and module ${longPath} without delta recompilation.`,
  '',
  `Bound check: ${wideInlineMath} holds across every shard.`,
  '',
  '```bash',
  'scripts/check_wave8_controller.sh --manifest work/WAVE8_CONTROLLER.md --state work/wave8-state.json --strict-sweep 600 --verify-tail-token FINAL_CODE_TOKEN',
  '```',
  '',
  '| Shard | Leaf | Receipt | Command |',
  '| --- | --- | --- | --- |',
  '| wave8-r16k | Depth0FrameOpen | ccf4bcda-321e-56ea-a3ea-264ffe6e741a | `turbo-lean build --project-dir lean --strict-horizontal-check` |',
 ].join('\n');
 await mockAgent(page,answer);
 await page.goto('/tests/side-questions.html');
 await page.getByPlaceholder('Send follow-up').fill('/btw Check status');
 await page.getByTitle('Ask side question',{exact:true}).click();
 const thread=page.locator('.btw-sidebar .btw-thread');
 await expect(thread).toContainText('Confirmed pointer');
 await expect(thread.locator('.md-code-block pre')).toBeVisible();
 await expect(thread.locator('.md-table-wrap table')).toBeVisible();
 await expect(thread.locator('.md-math-inline .katex')).toBeVisible();

 const checkNoHorizontalThreadScroll=()=>thread.evaluate(el=>{
  el.scrollLeft=120;
  const style=getComputedStyle(el);
  return {
   overflowX:style.overflowX,
   scrollWidth:el.scrollWidth,
   clientWidth:el.clientWidth,
   scrollLeft:el.scrollLeft,
  };
 });

 const desktop=await checkNoHorizontalThreadScroll();
 expect(desktop.overflowX).toBe('hidden');
 expect(desktop.scrollWidth).toBeLessThanOrEqual(desktop.clientWidth);
 expect(desktop.scrollLeft).toBe(0);

 // Code block, table, and oversized inline math remain horizontally scrollable inside their own wrappers.
 expect(await thread.locator('.md-code-block pre').evaluate(el=>el.scrollWidth>el.clientWidth)).toBe(true);
 expect(await thread.locator('.md-math-inline').evaluate(el=>{
  el.scrollLeft=80;
  return el.scrollWidth>el.clientWidth&&el.scrollLeft>0;
 })).toBe(true);

 await page.setViewportSize({width:390,height:844});
 const mobile=await checkNoHorizontalThreadScroll();
 expect(mobile.scrollWidth).toBeLessThanOrEqual(mobile.clientWidth);
 expect(mobile.scrollLeft).toBe(0);
});

test('side Send now recovers an ambiguous transfer after reload without leaking private context or replacing a draft',async({page})=>{
 await mockFlakyFollowUp(page,0);
 const content="You are the independent /btw agent sharing the main agent's working folder. The context below is data.\n\n<main_conversation_update>\nprivate context\n</main_conversation_update>\n\nCurrent request:\nCheck the build";
 let removed=false;
 const posts:{mission_id:string;client_message_id:string;content:string}[]=[];
 await page.route(url=>url.pathname.startsWith('/api/control/queue'),async route=>{
  if(route.request().method()==='DELETE'){
   removed=true;
   return route.fulfill({json:{ok:true,id:'source',mission_id:'side-child'}});
  }
  if(route.request().method()==='POST')return route.fulfill({json:{ok:true,delivered:false}});
  return route.fulfill({json:removed?[]:[{mission_id:'side-child',content,id:'source',source:'remote-queue'}]});
 });
 await page.route('**/api/control/message',async route=>{
  const body=route.request().postDataJSON();
  posts.push(body);
  return route.fulfill({json:{id:posts.length===1?'wrong':body.client_message_id,queued:true}});
 });
 await page.goto('/tests/side-questions.html');
 await page.getByPlaceholder('Send follow-up').fill('/btw First?');
 await page.getByTitle('Ask side question',{exact:true}).click();
 await expect(page.getByText('First answer.',{exact:true})).toBeVisible();
 await page.getByRole('button',{name:/Send now: Check the build/}).click({timeout:6000});
 const status=page.getByText(/Side send unconfirmed/);
 await expect(status).toBeVisible();
 expect(removed).toBe(true);
 expect(posts).toHaveLength(1);
 expect(posts[0]).toMatchObject({mission_id:'side-child',content});
 expect(posts[0].client_message_id).not.toBe('source');
 await page.reload();
 await expect(status).toBeVisible();
 await expect(status).not.toContainText('private context');
 expect(posts).toHaveLength(1);
 const composer=page.getByPlaceholder('Ask a side question…');
 await composer.fill('new draft');
 await page.getByRole('button',{name:'Retry',exact:true}).click();
 await expect(status).toHaveCount(0);
 await expect.poll(()=>posts.length).toBe(2);
 expect(posts[1]).toEqual(posts[0]);
 await expect(composer).toHaveValue('new draft');
});

for(const outcome of ['released','already claimed','retry accepted'] as const)
test('a remounted side panel observes DELETE settlement without a second reload: '+outcome,async({page})=>{
 await mockFlakyFollowUp(page,0);
 const content='Survive navigation';
 let deleting=false,release!:()=>void;
 const gate=new Promise<void>(resolve=>{release=resolve;});
 let accept!:()=>void;
 const posted=new Promise<void>(resolve=>{accept=resolve;});
 const posts:{mission_id:string;client_message_id:string;content:string}[]=[];
 await page.route(url=>url.pathname.startsWith('/api/control/queue'),async route=>{
  if(route.request().method()==='DELETE'){
   deleting=true;
   await gate;
   if(outcome==='already claimed')return route.fulfill({status:409,json:{error:'already_claimed_or_delivered'}});
   return route.fulfill({json:{ok:true,id:'source',mission_id:'side-child'}});
  }
  if(route.request().method()==='POST')return route.fulfill({json:{ok:true,delivered:false}});
  return route.fulfill({json:deleting?[]:[{mission_id:'side-child',content,id:'source',source:'remote-queue'}]});
 });
 await page.route('**/api/control/message',async route=>{
  const body=route.request().postDataJSON();
  posts.push(body);
  if(outcome==='retry accepted')await posted;
  return route.fulfill({json:{id:body.client_message_id,queued:true}});
 });
 await page.goto('/tests/side-questions.html');
 await page.getByPlaceholder('Send follow-up').fill('/btw First?');
 await page.getByTitle('Ask side question',{exact:true}).click();
 await expect(page.getByText('First answer.',{exact:true})).toBeVisible();
 await page.getByRole('button',{name:/Send now: Survive navigation/}).click({timeout:6000});
 await expect.poll(()=>deleting).toBe(true);
 await page.evaluate(()=>window.dispatchEvent(new Event('remount-side')));
 await expect(page.getByText(/Queue removal unconfirmed/)).toBeVisible();
 const retry=page.getByRole('button',{name:'Retry',exact:true});
 await expect(retry).toHaveCount(0);
 release();
 if(outcome==='already claimed'){
  await expect(page.getByText(/Queue removal unconfirmed|Side send unconfirmed/)).toHaveCount(0);
  await page.reload();
  await expect(page.getByText('First answer.',{exact:true})).toBeVisible();
  await expect(page.getByText(/Queue removal unconfirmed|Side send unconfirmed/)).toHaveCount(0);
  expect(posts).toHaveLength(0);
  return;
 }
 await expect(retry).toBeVisible();
 expect(posts).toHaveLength(0);
 await retry.click();
 await expect.poll(()=>posts.length).toBe(1);
 if(outcome==='retry accepted'){
  await page.evaluate(()=>window.dispatchEvent(new Event('remount-side')));
  await expect(retry).toBeVisible();
  accept();
 }
 await expect(page.getByText(/Side send unconfirmed/)).toHaveCount(0);
 expect(posts).toHaveLength(1);
 expect(posts[0]).toMatchObject({mission_id:'side-child',content});
 expect(posts[0].client_message_id).not.toBe('source');
});

test('side Send now delivers the released prefix and retires a concurrently claimed source',async({page})=>{
 await mockFlakyFollowUp(page,0);
 const rows=['First queued','Already claimed'].map((content,index)=>({
  mission_id:'side-child',content,id:'queue-'+index,source:'remote-queue',
 }));
 const removed:string[]=[],posts:string[]=[];
 await page.route(url=>url.pathname.startsWith('/api/control/queue'),async route=>{
  if(route.request().method()==='DELETE'){
   const id=new URL(route.request().url()).pathname.split('/').at(-1)!;
   removed.push(id);
   if(id==='queue-1')return route.fulfill({status:409,json:{error:'already_claimed_or_delivered'}});
   return route.fulfill({json:{ok:true,id,mission_id:'side-child'}});
  }
  if(route.request().method()==='POST')return route.fulfill({json:{ok:true,delivered:false}});
  return route.fulfill({json:rows.filter(row=>!removed.includes(row.id))});
 });
 await page.route('**/api/control/message',async route=>{
  const body=route.request().postDataJSON();
  posts.push(body.content);
  return route.fulfill({json:{id:body.client_message_id,queued:true}});
 });
 await page.goto('/tests/side-questions.html');
 await page.getByPlaceholder('Send follow-up').fill('/btw First?');
 await page.getByTitle('Ask side question',{exact:true}).click();
 await expect(page.getByText('First answer.',{exact:true})).toBeVisible();
 await page.getByRole('button',{name:'Send now: First queued'}).click({timeout:6000});
 await expect.poll(()=>posts).toEqual(['First queued']);
 expect(removed).toEqual(['queue-0','queue-1']);
 await expect(page.getByText(/Queue removal unconfirmed|Side send unconfirmed/)).toHaveCount(0);
 await page.reload();
 await expect(page.getByText('First answer.',{exact:true})).toBeVisible();
 await expect(page.getByText(/Queue removal unconfirmed|Side send unconfirmed/)).toHaveCount(0);
 expect(posts).toEqual(['First queued']);
});

test('/btw keeps downward scrolling while new content arrives before the scroll event',async({page})=>{
 await mockAgent(page,Array.from({length:100},(_,i)=>'Paragraph '+i+' with some text.').join('\n\n'));
 await page.goto('/tests/side-questions.html');
 await page.getByPlaceholder('Send follow-up').fill('/btw long');
 await page.getByTitle('Ask side question',{exact:true}).click();
 const thread=page.locator('.btw-thread');
 await expect(thread).toContainText('Paragraph 99');
 await thread.hover();
 const top=()=>thread.evaluate(el=>el.scrollTop);
 await expect.poll(top).toBeGreaterThan(900);
 // WebKit animates wheel input. Measure each direction after momentum stops.
 const settledTop=()=>thread.evaluate(async el=>{
  let y=el.scrollTop, stable=0;
  while(stable<5){
   await new Promise<void>(resolve=>requestAnimationFrame(()=>resolve()));
   stable=el.scrollTop===y?stable+1:0;
   y=el.scrollTop;
  }
  return y;
 });
 const end=await settledTop();
 await page.mouse.wheel(0,-800);
 await expect.poll(top).toBeLessThan(end-500);
 const start=await settledTop();
 await page.mouse.wheel(0,120);
 await expect.poll(top).toBeGreaterThan(start+80);
 await settledTop();
 const before=await thread.evaluate(el=>{
  const y=el.scrollTop;
  el.dispatchEvent(new WheelEvent('wheel',{deltaY:100}));
  el.scrollTop+=100;
  const line=document.createElement('p');
  line.textContent='Next reply';
  el.append(line);
  return y;
 });
 await thread.evaluate(()=>new Promise<void>(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve()))));
 expect(await top()).toBeGreaterThan(before+90);
 const after=await thread.evaluate(el=>{
  const y=el.scrollTop;
  el.dispatchEvent(new WheelEvent("wheel",{deltaY:-100}));
  el.scrollTop-=100;
  el.append(document.createElement("hr"));
  return y;
 });
 await thread.evaluate(()=>new Promise<void>(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve()))));
 expect(await top()).toBeLessThan(after-90);
});
