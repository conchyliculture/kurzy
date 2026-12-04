'use strict';

// No dependencies. All user-controlled data goes through textContent /
// setAttribute, never innerHTML.

function el(tag, attrs, text) {
    const node = document.createElement(tag);
    for (const [name, value] of Object.entries(attrs || {})) {
        node.setAttribute(name, value);
    }
    if (text !== undefined && text !== null) {
        node.textContent = String(text);
    }
    return node;
}

// Only http(s) targets become clickable; anything else (e.g. legacy
// javascript: rows stored before the server-side check) is shown as text.
function safeLink(url, text) {
    if (/^https?:\/\//i.test(url)) {
        return el('a', {href: url, rel: 'noopener noreferrer'}, text);
    }
    return el('span', {}, text);
}

function cell(child, attrs) {
    const td = el('td', attrs);
    td.append(child);
    return td;
}

let toastTimer = null;
function toast(message, isError) {
    const box = document.getElementById('toast');
    box.textContent = message;
    box.classList.toggle('error', Boolean(isError));
    box.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => box.classList.remove('show'), 4000);
}

// Calls the JSON API. Resolves with the parsed body, rejects with an Error
// carrying the server's message when there is one.
async function api(method, url, data) {
    const options = {method: method, headers: {'Accept': 'application/json'}};
    if (data) {
        options.body = new URLSearchParams(data);
    }
    const response = await fetch(url, options);
    let body = {};
    try {
        body = await response.json();
    } catch (e) {
        // Non-JSON answer: fall through with an empty body.
    }
    if (!response.ok || body.success === false) {
        throw new Error(body.msg || `Request failed (HTTP ${response.status})`);
    }
    return body;
}

// Client-side sorting of the admin list. The server sends newest first,
// which is also the initial state here.
let currentList = [];
let sortState = {key: 'timestamp', dir: 'desc'};

const textCompare = (a, b) => String(a).localeCompare(String(b), undefined, {numeric: true, sensitivity: 'base'});
const SORTERS = {
    timestamp: (a, b) => textCompare(a.timestamp, b.timestamp),
    short: (a, b) => textCompare(a.short, b.short),
    url: (a, b) => textCompare(a.url, b.url),
    counter: (a, b) => Number(a.counter) - Number(b.counter),
    // Links never seen sort as the oldest.
    last_seen: (a, b) => textCompare(a.last_seen || '', b.last_seen || '')
};
// Direction used the first time a column is clicked.
const FIRST_DIR = {timestamp: 'desc', short: 'asc', url: 'asc', counter: 'desc', last_seen: 'desc'};

function sortedList() {
    const compare = SORTERS[sortState.key];
    const sign = sortState.dir === 'asc' ? 1 : -1;
    // Array#sort is stable: ties keep the server's newest-first order.
    return [...currentList].sort((a, b) => sign * compare(a, b));
}

function updateSortHeaders() {
    for (const th of document.querySelectorAll('th[data-sort]')) {
        if (th.dataset.sort === sortState.key) {
            th.setAttribute('aria-sort', sortState.dir === 'asc' ? 'ascending' : 'descending');
        } else {
            th.removeAttribute('aria-sort');
        }
    }
}

function sortBy(key) {
    if (!SORTERS[key]) {
        return;
    }
    if (sortState.key === key) {
        sortState.dir = sortState.dir === 'asc' ? 'desc' : 'asc';
    } else {
        sortState = {key: key, dir: FIRST_DIR[key]};
    }
    renderList();
}

// "never" if the link was never used, "before tracking" if it was used
// before last_seen existed (count > 0 but no date).
function lastSeenCell(elem) {
    if (elem.last_seen) {
        return el('td', {class: 'date', title: String(elem.last_seen)}, String(elem.last_seen).slice(0, 10));
    }
    const text = Number(elem.counter) > 0 ? 'before tracking' : 'never';
    return el('td', {class: 'date muted'}, text);
}

function showList(list) {

    currentList = list;
    renderList();
}

function renderList() {
    const list = sortedList();
    const tbody = document.getElementById('list_body');
    tbody.replaceChildren();
    updateSortHeaders();
    for (const elem of list) {
        const del = el('button', {type: 'button', class: 'outline secondary del', 'aria-label': `Delete ${elem.short}`}, '✕');
        del.addEventListener('click', () => deleteShort(elem.short));

        const row = el('tr');
        row.append(
            el('td', {class: 'date', title: String(elem.timestamp)}, String(elem.timestamp).slice(0, 10)),
            cell(safeLink(elem.url, elem.short), {class: 'url'}),
            cell(safeLink(elem.url, elem.url), {class: 'dest', title: String(elem.url)}),
            el('td', {}, elem.counter),
            lastSeenCell(elem),
            cell(del)
        );
        tbody.append(row);
    }
    document.getElementById('list_status').textContent = list.length ? '' : 'No short links yet.';
}

async function loadList() {
    const status = document.getElementById('list_status');
    try {
        const data = await api('GET', '/l/list');
        showList(data.list);
    } catch (err) {
        document.getElementById('list_body').replaceChildren();
        status.textContent = err.message;
    }
}

async function deleteShort(short) {
    const path = String(short).split('/').map(encodeURIComponent).join('/');
    try {
        await api('POST', `/d/${path}`);
        toast('Link deleted');
        loadList();
    } catch (err) {
        toast(`Error deleting link: ${err.message}`, true);
    }
}

async function addLink(event) {
    event.preventDefault();
    const form = event.target;
    const result = document.getElementById('add_result');
    const shortField = form.elements.shorturl;
    try {
        const res = await api('POST', '/a/add', {url: form.elements.url.value, shorturl: shortField.value});
        const link = `${document.location.origin}/${res.short}`;
        result.replaceChildren('Short link: ', el('a', {href: link}, link));
        shortField.removeAttribute('aria-invalid');
        toast('Link added');
    } catch (err) {
        result.replaceChildren(`Error adding short link: ${err.message}`);
        shortField.setAttribute('aria-invalid', 'true');
        toast('Error adding link', true);
    }
}

async function login(event) {
    event.preventDefault();
    const error = document.getElementById('login_error');
    error.textContent = '';
    try {
        await api('POST', '/l/login', {password: event.target.elements.password.value});
        location.reload();
    } catch (err) {
        error.textContent = err.message;
    }
}

async function logout(event) {
    event.preventDefault();
    try {
        await api('POST', '/l/logout');
    } catch (err) {
        // Already logged out: reloading shows the right state anyway.
    }
    location.reload();
}

function selectTab(name) {
    for (const button of document.querySelectorAll('[data-tab]')) {
        const active = button.dataset.tab === name;
        button.classList.toggle('outline', !active);
        if (active) {
            button.setAttribute('aria-current', 'true');
        } else {
            button.removeAttribute('aria-current');
        }
        document.getElementById(button.dataset.tab).hidden = !active;
    }
    if (name === 'list') {
        loadList();
    }
}

function on(selector, type, handler) {
    for (const node of document.querySelectorAll(selector)) {
        node.addEventListener(type, handler);
    }
}

document.addEventListener('DOMContentLoaded', () => {
    on('#addform', 'submit', addLink);
    on('#loginform', 'submit', login);
    on('#logout', 'click', logout);
    on('[data-tab]', 'click', (e) => selectTab(e.currentTarget.dataset.tab));
    on('th[data-sort]', 'click', (e) => sortBy(e.currentTarget.dataset.sort));
    on('th[data-sort]', 'keydown', (e) => {
        if (e.key === 'Enter' || e.key === ' ') {
            e.preventDefault();
            sortBy(e.currentTarget.dataset.sort);
        }
    });

    on('[data-open]', 'click', (e) => {
        e.preventDefault();
        const dialog = document.getElementById(e.currentTarget.dataset.open);
        dialog.showModal();
        const field = dialog.querySelector('input');
        if (field) {
            field.focus();
        }
    });
    on('[data-close]', 'click', (e) => e.currentTarget.closest('dialog').close());
    // Clicking the backdrop (outside the article) closes a dialog.
    on('dialog', 'click', (e) => {
        if (e.target === e.currentTarget) {
            e.currentTarget.close();
        }
    });
});
