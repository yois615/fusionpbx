/*
 * FusionPBX - searchable recording selects.
 * Adapted from upstream searchable selects (#8017, #8023, #8025):
 * case-insensitive option/optgroup matching and a native select as source of truth.
 */
(() => {
	'use strict';
	const script = document.currentScript;
	// Translations come from FusionPBX's active language catalog. If a page
	// has not supplied them, leave its native select controls available.
	let labels;
	try { labels = JSON.parse(script.dataset.labels || '{}'); } catch (_) { return; }
	if (!["label-recordings","label-recording","label-select","label-none","label-search","title-add","label-inline_uploading","label-inline_no_results","message-inline_upload_wait","message-inline_upload_size","message-inline_upload_failed","message-inline_upload_response"].every(key => typeof labels[key] === 'string' && labels[key])) return;
	const language = script.dataset.language || 'en-us';
	const direction = /^(ar|he)(-|$)/i.test(language) ? 'rtl' : 'ltr';
	class RecordingUploadError extends Error {}
	const endpoint = new URL('../../app/recordings/recording_upload.php', script.src);
	const selector = 'select.searchable_recording_select';
	const widgets = new Map();
	const uploaded = new Map();
	// Track requests until they finish, even if an editor replaces its select.
	const uploadsInProgress = new Map();
	let active = null;
	let consumeEscapeKeyup = false;

	function button(text, className) {
		const b = document.createElement('button');
		b.type = 'button';
		b.dir = 'auto';
		b.lang = language;
		b.className = className;
		b.textContent = text;
		return b;
	}
	function recordingCategory(select) {
		return select.dataset.recordingCategoryId ?
			document.getElementById(select.dataset.recordingCategoryId) : null;
	}
	function eligible(select) {
		if (select.dataset.recordingCategoryId) {
			return recordingCategory(select)?.value === 'recordings';
		}
		return select.dataset.recordingMode !== 'phrase' ||
			document.getElementById('phrase_detail_function')?.selectedIndex === 0;
	}
	function valueFor(select, recording) {
		switch (select.dataset.recordingMode) {
			case 'path': case 'ringback': return recording.path;
			case 'phrase': return recording.phrase;
			case 'destination': return select.dataset.recordingValueTemplate.replace('${destination}', () => recording.filename);
			default: return recording.filename;
		}
	}
	function addOption(select, recording) {
		const value = valueFor(select, recording);
		const dynamic = !!select.dataset.recordingCategoryId;
		const existing = Array.from(select.options).find(option => option.value === value &&
			(dynamic || option.parentNode.dataset.type === 'recordings'));
		if (existing) return existing;
		// A dynamic destination picker already has a separate category select.
		if (dynamic) {
			// Do not implicitly select the first upload in another empty destination.
			if (!select.options.length) select.appendChild(new Option('', ''));
			const option = new Option(recording.name, value);
			option.id = recording.recording_uuid;
			select.appendChild(option);
			return option;
		}
		let group = select.querySelector('optgroup[data-type="recordings"]');
		if (!group) {
			group = document.createElement('optgroup');
			group.dataset.type = 'recordings';
			group.label = labels['label-recordings'];
			select.appendChild(group);
		}
		const option = new Option(select.dataset.recordingMode === 'ringback' ? recording.filename : recording.name, value);
		group.appendChild(option);
		return option;
	}

	function sync(widget) {
		const {select, trigger, wrapper} = widget;
		const label = select.options[select.selectedIndex]?.label || '';
		if (trigger.textContent !== label) trigger.textContent = label;
		trigger.setAttribute('aria-label', widget.label + ': ' + (label || labels['label-none']));
		trigger.disabled = select.matches(':disabled') || widget.busy;
		wrapper.hidden = Boolean(widget.nativeHidden) || select.style.display === 'none';
	}
	function close(restoreFocus = false) {
		if (!active) return;
		const widget = active;
		active = null;
		widget.panel.remove();
		widget.trigger.setAttribute('aria-expanded', 'false');
		if (restoreFocus && widget.trigger.isConnected) widget.trigger.focus();
	}
	function position(widget) {
		const rect = widget.trigger.getBoundingClientRect();
		const panel = widget.panel;
		panel.style.minWidth = Math.min(Math.max(rect.width, 230), window.innerWidth - 16) + 'px';
		panel.style.maxWidth = Math.max(100, window.innerWidth - 16) + 'px';
		const left = direction === 'rtl' ? rect.right - panel.offsetWidth : rect.left;
		panel.style.left = Math.max(8, Math.min(left, window.innerWidth - panel.offsetWidth - 8)) + 'px';
		const below = window.innerHeight - rect.bottom;
		if (below < panel.offsetHeight + 4 && rect.top > below) {
			panel.style.top = 'auto';
			panel.style.bottom = (window.innerHeight - rect.top + 4) + 'px';
		} else {
			panel.style.bottom = 'auto';
			panel.style.top = (rect.bottom + 4) + 'px';
		}
	}
	function choose(widget, option) {
		if (widget.select.matches(':disabled') || !widget.select.isConnected) return;
		//Select the exact option (even if two options have the same value).
		widget.select.selectedIndex = option.index;
		close(true);
		sync(widget);
		widget.select.dispatchEvent(new Event('change', {bubbles: true}));
	}
	function render(widget) {
		const {select, search, results} = widget;
		const filter = search.value.normalize('NFC').toLowerCase();
		const add = widget.panel.querySelector('.recording_select_add');
		if (add) add.style.display = filter ? 'none' : '';
		results.replaceChildren();
		widget.items = [];
		let currentGroup = null;
		let section = results;
		for (const option of select.options) {
			if (option.disabled || option.parentNode.disabled) continue;
			const group = option.parentNode.tagName === 'OPTGROUP' ? option.parentNode : null;
			const label = option.label;
			if (!label.normalize('NFC').toLowerCase().includes(filter) &&
				!option.value.normalize('NFC').toLowerCase().includes(filter) &&
				!(group?.label || '').normalize('NFC').toLowerCase().includes(filter)) continue;
			if (group !== currentGroup) {
				section = results;
				if (group) {
					section = document.createElement('div');
					section.className = 'recording_select_section';
					results.appendChild(section);
					const heading = document.createElement('div');
					heading.className = 'recording_select_group';
					heading.dir = 'auto';
					heading.textContent = group.label;
					section.appendChild(heading);
				}
			}
			currentGroup = group;
			const item = button(label || '(' + labels['label-none'] + ')', 'recording_select_item');
			item.setAttribute('aria-pressed', String(option.selected));
			item.addEventListener('click', () => choose(widget, option));
			section.appendChild(item);
			widget.items.push(item);
		}
		if (!widget.items.length) {
			const empty = document.createElement('div');
			empty.className = 'recording_select_group';
			empty.textContent = labels['label-inline_no_results'];
			results.appendChild(empty);
		}
		position(widget);
	}
	async function request(url, options) {
		const response = await fetch(url, {credentials: 'same-origin', ...options});
		let data;
		try { data = await response.json(); }
		catch (_) {
			if (response.status === 413) throw new RecordingUploadError(labels['message-inline_upload_size']);
			throw new RecordingUploadError(labels['message-inline_upload_response']);
		}
		if (!response.ok) throw new RecordingUploadError(data.error || labels['message-inline_upload_failed']);
		return data;
	}
	async function upload(widget, file) {
		const {select, trigger} = widget;
		if (!file || widget.busy || !select.isConnected || select.matches(':disabled') || !eligible(select)) return;
		const category = recordingCategory(select);
		const categoryWasDisabled = category?.disabled;
		const domain = select.dataset.recordingUpload;
		const url = new URL(endpoint);
		url.searchParams.set('domain_uuid', domain);
		close();
		widget.busy = true;
		// Keep the initiating dynamic destination in Recordings until the
		// uploaded option can be selected.
		if (category) category.disabled = true;
		uploadsInProgress.set(widget, select.form);
		trigger.disabled = true;
		trigger.textContent = labels['label-inline_uploading'];
		try {
			const {token} = await request(url, {cache: 'no-store'});
			const form = new FormData();
			form.append('domain_uuid', domain);
			form.append(token.name, token.hash);
			form.append('file', file);
			const recording = await request(endpoint, {method: 'POST', body: form});
			uploaded.set(recording.recording_uuid, {domain, recording});
			//Make the recording available in other recording selects, without
			//changing their selection or triggering their onchange handlers.
			for (const other of document.querySelectorAll(selector)) {
				if (other.dataset.recordingUpload !== domain || !eligible(other) ||
					other.recordingDestinationRequest?.readyState < 4) continue;
				addOption(other, recording);
			}
			if (select.isConnected && eligible(select) && !select.matches(':disabled')) {
				const option = addOption(select, recording);
				select.selectedIndex = option.index;
				select.dispatchEvent(new Event('change', {bubbles: true}));
			}
		} catch (error) {
			if (!(error instanceof RecordingUploadError)) console.error(error);
			window.alert(error instanceof RecordingUploadError ? error.message : labels['message-inline_upload_failed']);
		} finally {
			uploadsInProgress.delete(widget);
			if (category) category.disabled = categoryWasDisabled;
			widget.busy = false;
			sync(widget);
			if (trigger.isConnected) trigger.focus();
		}
	}
	function open(widget) {
		if (widget.trigger.disabled) return;
		if (active === widget) { close(true); return; }
		close();
		const panel = document.createElement('div');
		panel.className = 'recording_select_panel';
		panel.lang = language;
		panel.dir = direction;
		panel.setAttribute('role', 'dialog');
		panel.setAttribute('aria-label', labels['label-recordings']);
		const search = document.createElement('input');
		search.type = 'search';
		search.dir = 'auto';
		search.className = 'formfld recording_select_search';
		search.placeholder = labels['label-search'];
		search.setAttribute('aria-label', labels['label-search']);
		search.autocomplete = 'off';
		panel.appendChild(search);
		if (widget.select.dataset.recordingUpload && eligible(widget.select)) {
			const add = button('+ ' + labels['title-add'] + '…', 'recording_select_item recording_select_add');
			add.addEventListener('click', () => {
				const input = document.createElement('input');
				input.type = 'file';
				input.accept = '.wav,.mp3,.ogg';
				input.addEventListener('change', () => upload(widget, input.files[0]), {once: true});
				input.click();
			});
			panel.appendChild(add);
		}
		const results = document.createElement('div');
		results.className = 'recording_select_results';
		panel.appendChild(results);
		Object.assign(widget, {panel, search, results});
		active = widget;
		document.body.appendChild(panel);
		widget.trigger.setAttribute('aria-expanded', 'true');
		search.addEventListener('input', () => render(widget));
		panel.addEventListener('keydown', event => {
			// The theme handles shortcuts on window, even when default is prevented.
			event.stopPropagation();
			if (event.isComposing) return;
			if (event.key === 'Escape') {
				event.preventDefault();
				consumeEscapeKeyup = true;
				close(true);
				return;
			}
			if (!['ArrowDown', 'ArrowUp', 'Enter'].includes(event.key)) return;
			if (event.key === 'Enter') {
				if (event.target === search) {
					event.preventDefault();
					// An empty search starts with the blank (None) option.
					if (search.value.trim()) widget.items[0]?.click();
				}
				return;
			}
			event.preventDefault();
			const items = Array.from(panel.querySelectorAll('button')).filter(item => item.style.display !== 'none');
			const index = items.indexOf(document.activeElement);
			const next = index < 0 ? (event.key === 'ArrowDown' ? 0 : items.length - 1) :
				(index + (event.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length;
			items[next]?.focus();
		});
		// Other theme shortcuts (e.g. Delete) also listen for keyup.
		panel.addEventListener('keyup', event => event.stopPropagation());
		render(widget);
		search.focus();
	}
	function enhance(select) {
		const width = select.getBoundingClientRect().width;
		const wrapper = document.createElement('span');
		wrapper.className = 'recording_select_wrapper';
		const trigger = button('', 'formfld recording_select_trigger');
		trigger.dir = direction;
		trigger.setAttribute('aria-expanded', 'false');
		trigger.setAttribute('aria-haspopup', 'dialog');
		const label = select.labels?.[0]?.textContent || select.getAttribute('aria-label') || labels['label-recording'];
		trigger.setAttribute('aria-label', label);
		wrapper.style.width = width > 0 ? width + 'px' : (select.style.width && select.style.width !== 'auto' ? select.style.width : '220px');
		wrapper.appendChild(trigger);
		const tabindex = select.getAttribute('tabindex');
		const nativeHidden = select.hidden;
		const widget = {select, wrapper, trigger, tabindex, nativeHidden, label, busy: false};
		widgets.set(select, widget);
		trigger.addEventListener('click', () => open(widget));
		select.addEventListener('change', () => sync(widget));
		sync(widget);
		// Hide the native control before inserting its replacement, even without theme CSS.
		select.hidden = true;
		select.classList.add('recording_select_native');
		select.tabIndex = -1;
		select.parentNode.insertBefore(wrapper, select);
	}
	function refresh() {
		for (const [select, widget] of widgets) {
			if (!select.isConnected || !select.matches(selector)) {
				if (active === widget) close();
				widget.wrapper.remove();
				select.classList.remove('recording_select_native');
				select.hidden = widget.nativeHidden;
				if (widget.tabindex === null) select.removeAttribute('tabindex');
				else select.setAttribute('tabindex', widget.tabindex);
				widgets.delete(select);
			}
		}
		for (const select of document.querySelectorAll(selector)) {
			if (eligible(select) && !(select.recordingDestinationRequest?.readyState < 4)) {
				for (const {domain, recording} of uploaded.values()) {
					if (domain === select.dataset.recordingUpload) addOption(select, recording);
				}
			}
			if (!widgets.has(select)) enhance(select);
			else if (!widgets.get(select).busy) sync(widgets.get(select));
		}
		if (active && (active.select.matches(':disabled') || active.wrapper.hidden || !active.trigger.getClientRects().length)) close();
	}
	let scheduled = false;
	function schedule() {
		if (scheduled) return;
		scheduled = true;
		requestAnimationFrame(() => { scheduled = false; refresh(); });
	}
	function init() {
		refresh();
		//Some FusionPBX editors replace selects with editable text fields, or
		//build their options dynamically. Reconcile after those DOM changes.
		new MutationObserver(records => {
			if (records.some(record => record.target instanceof Element &&
				(record.target.matches('select, optgroup, option, fieldset') ||
					Array.from(record.addedNodes).concat(Array.from(record.removedNodes)).some(node =>
						node instanceof Element && (node.matches(selector) || node.querySelector(selector)))))) schedule();
		}).observe(document.body, {subtree: true, childList: true, attributes: true, attributeFilter: ['disabled', 'style', 'selected', 'class']});
		document.addEventListener('change', schedule);
		// The theme's Enter shortcut invokes form.submit() directly, bypassing
		// the submit event. Intercept the keystroke before it reaches window.
		window.addEventListener('keydown', event => {
			if (event.key === 'Escape' && !event.repeat && !active) consumeEscapeKeyup = false;
			if (event.key === 'Enter' && uploadsInProgress.size &&
				!(active && active.panel.contains(event.target))) {
				event.preventDefault();
				event.stopPropagation();
				if (!event.repeat) window.alert(labels['message-inline_upload_wait']);
			}
		}, true);
		// Escape restores focus to the trigger before keyup. Consume that
		// release at capture phase so the theme cannot toggle the domain picker.
		window.addEventListener('keyup', event => {
			if (event.key === 'Escape' && consumeEscapeKeyup) {
				consumeEscapeKeyup = false;
				event.preventDefault();
				event.stopPropagation();
			}
		}, true);
		window.addEventListener('blur', () => { consumeEscapeKeyup = false; });
		document.addEventListener('submit', event => {
			if (Array.from(uploadsInProgress.values()).includes(event.target)) {
				event.preventDefault();
				window.alert(labels['message-inline_upload_wait']);
			}
		}, true);
		document.addEventListener('pointerdown', event => {
			if (active && !active.panel.contains(event.target) && !active.wrapper.contains(event.target)) close();
		});
		document.addEventListener('focusin', event => {
			if (active && !active.panel.contains(event.target) && !active.wrapper.contains(event.target)) close();
		});
		window.addEventListener('resize', () => { if (active) position(active); });
		window.addEventListener('scroll', event => {
			if (active && !active.panel.contains(event.target)) position(active);
		}, true);
	}
	if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
	else init();
})();
