'use strict';

const find = id => document.getElementById(id);
const token = location.hash.slice(1);
history.replaceState(null, '', location.pathname);
const rows = [];
let reviewID = null;
let revision = 0;
let working = false;

function changed() {
  revision += 1;
  reviewID = null;
  find('send').disabled = true;
  find('estimate').textContent = '';
  find('style').textContent = 'Review your edits to update the proofs and tape estimate.';
  for (const row of rows) {
    row.image.hidden = true;
    row.notes.textContent = '';
  }
}

function addRow(name) {
  if (rows.length >= 24) {
    find('notice').textContent = 'A project can contain up to 24 items.';
    return;
  }
  const index = rows.length + 1;
  const row = document.createElement('article');
  row.className = 'row';
  // The template is constant. Typed text always goes through a field or textContent.
  row.innerHTML = '<div class="row-head"><h2></h2><label class="check"><input type="checkbox" checked>Include</label></div>' +
    '<div class="fields"><div class="name"><label>Name</label><input maxlength="80"></div>' +
    '<div><label>Second line</label><input maxlength="80" placeholder="Optional"></div>' +
    '<div><label>Copies</label><input type="number" min="1" max="50" inputmode="numeric" value="1"></div></div>' +
    '<img class="proof" hidden><p class="notes"></p>';
  row.querySelector('h2').textContent = 'Item ' + index;
  const [toggle, title, detail, copies] = row.querySelectorAll('input');
  const labels = row.querySelectorAll('.fields label');
  [title, detail, copies].forEach((field, offset) => {
    field.id = 'item-' + index + '-' + offset;
    labels[offset].htmlFor = field.id;
  });
  toggle.setAttribute('aria-label', 'Include item ' + index);
  title.value = name;
  const state = { toggle, title, detail, copies, include: null, image: row.querySelector('img'), notes: row.querySelector('.notes') };
  toggle.addEventListener('change', () => { state.include = toggle.checked; changed(); });
  [title, detail, copies].forEach(field => field.addEventListener('input', changed));
  rows.push(state);
  find('rows').append(row);
  find('add').disabled = rows.length >= 24;
}

async function request(path, data) {
  const response = await fetch(path, {
    method: 'POST',
    headers: {'Content-Type': 'application/json', Authorization: 'Bearer ' + token},
    body: JSON.stringify(data),
    cache: 'no-store'
  });
  const value = await response.json();
  if (!response.ok) throw new Error(value.message);
  return value;
}

async function preview() {
  if (working) return;
  const at = revision;
  working = true;
  find('preview').disabled = true;
  find('send').disabled = true;
  reviewID = null;
  find('notice').textContent = 'Reviewing labels on your Mac…';
  try {
    const value = await request('/preview', {
      project: find('project').value,
      items: rows.map(row => {
        const item = { name: row.title.value, detail: row.detail.value, copies: Number(row.copies.value) };
        if (row.include !== null) item.include = row.include;
        return item;
      })
    });
    if (revision !== at) {
      find('notice').textContent = 'Review the updated list.';
      return;
    }
    for (const result of value.rows) {
      const row = rows[result.row - 1];
      row.toggle.checked = result.included;
      row.image.hidden = !result.preview;
      if (result.preview) {
        row.image.src = 'data:image/png;base64,' + result.preview;
        row.image.alt = 'Print proof for ' + row.title.value;
      }
      const notes = [];
      if (result.duplicate_of) notes.push('Matches item ' + result.duplicate_of);
      if (result.existing) notes.push('Name found in Mac Queue or History');
      if (notes.length) notes.push(result.included ? 'Included' : 'Skipped');
      if (result.problem) notes.push(result.problem);
      row.notes.textContent = notes.concat(result.warnings).join(' · ');
    }
    find('style').textContent = value.style + ' · ' + value.length_mm + ' mm each';
    find('estimate').textContent = value.label_count + (value.label_count === 1 ? ' label · ' : ' labels · ') + value.tape_mm + ' mm of continuous tape';
    find('notice').textContent = value.problems.join(' · ');
    reviewID = value.review_id;
    find('send').disabled = !reviewID;
  } catch (error) {
    find('notice').textContent = error.message || 'Could not reach your Mac.';
  } finally {
    working = false;
    find('preview').disabled = false;
  }
}

find('editor').addEventListener('submit', event => event.preventDefault());
find('project').addEventListener('input', changed);
find('start').addEventListener('click', () => {
  const names = find('items').value.split(/\r?\n/).map(line => line.trim()).filter(Boolean);
  if (!names.length || names.length > 24) {
    find('notice').textContent = 'Enter 1 to 24 items, one per line.';
    return;
  }
  names.forEach(addRow);
  find('entry').hidden = true;
  find('review').hidden = false;
  preview();
});
find('add').addEventListener('click', () => {
  addRow('');
  changed();
  rows[rows.length - 1].title.focus();
});
find('preview').addEventListener('click', preview);
find('send').addEventListener('click', async () => {
  if (!reviewID || working) return;
  working = true;
  const fields = Array.from(find('editor').querySelectorAll('input, button'));
  const disabled = fields.map(field => field.disabled);
  fields.forEach(field => { field.disabled = true; });
  try {
    await request('/submit', {review_id: reviewID});
    find('notice').textContent = '';
    find('editor').hidden = true;
    find('done').hidden = false;
  } catch (error) {
    find('notice').textContent = error.message || 'Could not reach your Mac. Try sending again.';
  } finally {
    fields.forEach((field, index) => { field.disabled = disabled[index]; });
    working = false;
  }
});

if (/^[A-Za-z0-9_-]{43}$/.test(token)) {
  find('editor').hidden = false;
} else {
  find('notice').textContent = 'Open the pairing link from Supvan Print on your Mac.';
}
