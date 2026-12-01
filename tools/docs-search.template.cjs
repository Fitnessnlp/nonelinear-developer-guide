(() => {
  if (window.__nlDocsSearch) return;
  window.__nlDocsSearch = true;
  const data = __SEARCH_DATA__;
  const migrations = __ANCHOR_MIGRATIONS__;
  const normalize = value => value.toLowerCase().normalize('NFKC');
  const entries = data.map(entry => ({ ...entry, key: normalize(entry.title + ' ' + entry.heading + ' ' + entry.text) }));
  const dialog = document.createElement('dialog');
  dialog.id = 'nl-search';
  dialog.setAttribute('aria-label', '搜索非线智能-NoneLinear技术文档');
  dialog.innerHTML = '<div class="nl-search-head"><label class="nl-search-label" for="nl-search-input">搜索文档<input id="nl-search-input" type="search" autocomplete="off" placeholder="模型名称、配置步骤、错误信息…" aria-describedby="nl-search-status"></label><button id="nl-search-close" type="button" aria-label="关闭搜索">关闭</button></div><p id="nl-search-status" role="status" aria-live="polite"></p><ul id="nl-search-results"></ul>';
  document.body.append(dialog);
  const input = dialog.querySelector('input');
  const results = dialog.querySelector('ul');
  const status = dialog.querySelector('[role="status"]');
  let opener;
  function render() {
    const query = normalize(input.value.trim());
    const words = query.split(/\s+/).filter(Boolean);
    const matches = words.length ? entries.filter(e => words.every(w => e.key.includes(w)))
      .map(e => ({ e, score: words.reduce((n, w) => n + (normalize(e.heading).includes(w) ? 8 : 0) + (normalize(e.title).includes(w) ? 5 : 0), 0) }))
      .sort((a, b) => b.score - a.score).map(x => x.e) : [];
    results.replaceChildren();
    status.textContent = !query ? '输入关键词，直接跳转到相关章节。试试「429」或「Nano Banana」。' : matches.length ? `找到 ${matches.length} 个相关章节${matches.length > 30 ? '，显示前 30 个' : ''}` : '没有找到相关内容。试试模型 ID、错误码或更短的关键词。';
    for (const entry of matches.slice(0, 30)) {
      const item = document.createElement('li');
      const link = document.createElement('a');
      link.href = entry.url;
      const title = document.createElement('strong');
      title.textContent = entry.heading || entry.title;
      const path = document.createElement('small');
      path.textContent = entry.heading ? entry.title : '文档概览';
      const snippet = document.createElement('small');
      const index = Math.max(0, normalize(entry.text).indexOf(words[0]) - 36);
      snippet.textContent = (index ? '…' : '') + entry.text.slice(index, index + 135) + (entry.text.length > index + 135 ? '…' : '');
      link.append(title, path, snippet);
      link.addEventListener('click', () => dialog.close());
      item.append(link);
      results.append(item);
    }
  }
  function open(trigger) {
    if (!dialog.open) { opener = trigger || document.activeElement; dialog.showModal(); }
    render(); input.focus(); input.select();
  }
  dialog.querySelector('button').addEventListener('click', () => dialog.close());
  dialog.addEventListener('close', () => { if (opener?.isConnected) opener.focus(); });
  dialog.addEventListener('click', event => { if (event.target === dialog) { const r = dialog.getBoundingClientRect(); if (event.clientX < r.left || event.clientX > r.right || event.clientY < r.top || event.clientY > r.bottom) dialog.close(); } });
  input.addEventListener('input', render);
  input.addEventListener('keydown', event => {
    if (event.key === 'ArrowDown') { event.preventDefault(); results.querySelector('a')?.focus(); }
    if (event.key === 'Enter') { event.preventDefault(); results.querySelector('a')?.click(); }
  });
  window.addEventListener('keydown', event => {
    if (event.key === 'Escape' && dialog.open) { event.preventDefault(); event.stopImmediatePropagation(); dialog.close(); return; }
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') { event.preventDefault(); event.stopImmediatePropagation(); open(); }
  }, true);
  window.addEventListener('click', async event => {
    const target = event.target instanceof Element ? event.target : null;
    const searchButton = target?.closest('[data-doc-search], #search-bar-entry, #search-bar-entry-mobile');
    if (searchButton) {
      event.preventDefault(); event.stopImmediatePropagation(); open(searchButton); return;
    }
    // Static exports can lose cross-page fragments in the hosted client's router.
    const chapterLink = target?.closest('a[href*="#"]');
    if (chapterLink && !chapterLink.hasAttribute('download') && (!chapterLink.target || chapterLink.target === '_self') && event.button === 0 && !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey) {
      const destination = new URL(chapterLink.href, location.href);
      if (destination.origin === location.origin && destination.hash && destination.pathname.replace(/\/$/, '') !== location.pathname.replace(/\/$/, '')) {
        event.preventDefault(); event.stopImmediatePropagation();
        location.assign(destination.href); return;
      }
    }
    const button = target?.closest('button[data-copy]');
    if (button) {
      const label = button.textContent;
      try { await navigator.clipboard.writeText(button.dataset.copy); button.textContent = '已复制'; }
      catch { button.textContent = '请选中地址复制'; }
      button.setAttribute('aria-live', 'polite');
      setTimeout(() => { button.textContent = label; }, 2000);
    }
  }, true);
  function migrate() {
    let current;
    try { current = location.pathname.replace(/\/$/, '') + decodeURIComponent(location.hash); } catch { return; }
    const record = migrations.find(entry => entry.from === current);
    if (record) location.replace(record.to);
  }
  window.addEventListener('hashchange', migrate);
  window.addEventListener('mintlify:navigate', migrate);
  migrate();
})();
