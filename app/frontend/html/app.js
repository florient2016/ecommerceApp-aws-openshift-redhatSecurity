// No framework, no external script: the Content-Security-Policy only allows 'self'.
const session = localStorage.getItem("nimba-session") || crypto.randomUUID().replaceAll("-", "");
localStorage.setItem("nimba-session", session);
const euro = (c) => (c / 100).toFixed(2) + " EUR";

async function api(path, opts = {}) {
  const r = await fetch(path, { headers: { "Content-Type": "application/json" }, ...opts });
  if (!r.ok) throw new Error((await r.json().catch(() => ({}))).detail || r.statusText);
  return r.json();
}

async function loadProducts() {
  const list = document.getElementById("products");
  list.replaceChildren();
  for (const p of await api("/api/products")) {
    const li = document.createElement("li");
    li.textContent = `${p.name} · ${euro(p.price_cents)} `;
    const b = document.createElement("button");
    b.textContent = "Add";
    b.onclick = async () => { await api(`/api/cart/${session}/items`, { method: "POST", body: JSON.stringify({ sku: p.sku, quantity: 1 }) }); loadCart(); };
    li.append(b);
    list.append(li);
  }
}

async function loadCart() {
  const list = document.getElementById("cart");
  list.replaceChildren();
  for (const i of (await api(`/api/cart/${session}`)).items) {
    const li = document.createElement("li");
    li.textContent = `${i.sku} × ${i.quantity}`;
    list.append(li);
  }
}

document.getElementById("checkout").onsubmit = async (e) => {
  e.preventDefault();
  const out = document.getElementById("result");
  try {
    const card = { number: document.getElementById("card").value.replaceAll(" ", ""), expiry: document.getElementById("expiry").value };
    const o = await api("/api/orders", { method: "POST", body: JSON.stringify({ session, card }) });
    out.textContent = `Order ${o.order_id}: ${euro(o.amount_cents)}, ${o.status}`;
    loadCart();
    setTimeout(async () => { const s = await api(`/api/orders/${o.order_id}`); out.textContent = `Order ${s.order_id}: ${s.status}`; }, 4000);
  } catch (err) { out.textContent = `Error: ${err.message}`; }
};

loadProducts().then(loadCart).catch((e) => { document.getElementById("result").textContent = e.message; });
