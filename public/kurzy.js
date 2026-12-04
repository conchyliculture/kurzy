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

function showList(list) {
    const tbody = document.getElementById('list_body');
    tbody.replaceChildren();
    for (const elem of list) {
        const del = el('button', {type: 'button', class: 'outline secondary del', 'aria-label': `Delete ${elem.short}`}, '✕');
        del.addEventListener('click', () => deleteShort(elem.short));

        const row = el('tr');
        row.append(
            el('td', {class: 'date', title: String(elem.timestamp)}, String(elem.timestamp).slice(0, 10)),
            cell(safeLink(elem.url, elem.short), {class: 'url'}),
            cell(safeLink(elem.url, elem.url), {class: 'dest', title: String(elem.url)}),
            el('td', {}, elem.counter),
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
