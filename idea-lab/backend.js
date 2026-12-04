// Supabase adapter: gives the board the same small db/user API it used inside Claude
// (db.doc().set/update/delete/onSnapshot, db.collection().onSnapshot, user.id/can/profiles),
// stored in the `documents` table (collection, id, data jsonb) with email+password login and live updates.
(function () {
  const cfg = window.IDEA_LAB_CONFIG || {};
  const T = "documents";
  let sb, session;
  const listeners = new Set();
  let timer;

  const fail = (e) => {
    const o = new Error((e && e.message) || "error");
    const m = (e && e.message) || "";
    if ((e && e.code === "42501") || /row-level security|permission denied/i.test(m)) o.code = "invalid_argument";
    else if (!e || !e.code || /fetch|network|timeout/i.test(m)) o.code = "unavailable";
    else o.code = e.code;
    return o;
  };
  const split = (p) => { const i = p.indexOf("/"); return [p.slice(0, i), p.slice(i + 1)]; };
  const notifyAll = () => { clearTimeout(timer); timer = setTimeout(() => listeners.forEach((f) => f()), 150); };

  async function fetchCol(col) {
    const { data, error } = await sb.from(T).select("id,data").eq("collection", col);
    if (error) throw fail(error);
    return data;
  }

  const db = {
    doc(path) {
      const [col, id] = split(path);
      return {
        async set(data) { const { error } = await sb.rpc("doc_set", { c: col, i: id, d: data }); if (error) throw fail(error); },
        async update(patch) { const { error } = await sb.rpc("doc_patch", { c: col, i: id, p: patch }); if (error) throw fail(error); },
        async delete() { const { error } = await sb.from(T).delete().eq("collection", col).eq("id", id); if (error) throw fail(error); },
        onSnapshot(cb, errCb) {
          const run = async () => {
            try {
              const { data, error } = await sb.from(T).select("data").eq("collection", col).eq("id", id).maybeSingle();
              if (error) throw fail(error);
              cb({ exists: !!data, data: () => (data ? data.data : undefined) });
            } catch (e) { errCb && errCb(e); }
          };
          listeners.add(run); run(); return () => listeners.delete(run);
        },
      };
    },
    collection(col) {
      return {
        onSnapshot(cb, errCb) {
          const run = async () => {
            try {
              const rows = await fetchCol(col);
              cb({ docs: rows.map((r) => ({ id: r.id, data: () => r.data })), metadata: { fromCache: false } });
            } catch (e) { errCb && errCb(e); }
          };
          listeners.add(run); run(); return () => listeners.delete(run);
        },
      };
    },
  };

  const user = {
    async id() { return session.user.id; },
    async can() { return true; },
    async profiles(ids) {
      const out = {};
      const real = ids.filter((x) => /^[0-9a-f-]{36}$/i.test(x));
      if (real.length) {
        const { data } = await sb.from("profiles").select("id,name").in("id", real);
        (data || []).forEach((p) => (out[p.id] = { name: p.name }));
      }
      ids.forEach((x) => { if (!out[x] && cfg.LEGACY_USERS && cfg.LEGACY_USERS[x]) out[x] = { name: cfg.LEGACY_USERS[x] }; });
      return out;
    },
  };

  function loginScreen() {
    return new Promise((resolve) => {
      const d = document.createElement("div");
      d.className = "dlg on";
      d.innerHTML = `<form><h2>Idea Lab: sign in</h2>
        <div><label for="le">Email</label><input id="le" type="email" autocomplete="username" required></div>
        <div><label for="lp">Password</label><input id="lp" type="password" autocomplete="current-password" required></div>
        <p class="note" id="lm" role="alert"></p>
        <div class="btns"><button class="pri" type="submit">Sign in</button></div></form>`;
      document.body.appendChild(d);
      d.querySelector("form").onsubmit = async (ev) => {
        ev.preventDefault();
        const m = d.querySelector("#lm"); m.textContent = "Signing in…";
        const { data, error } = await sb.auth.signInWithPassword({ email: d.querySelector("#le").value.trim(), password: d.querySelector("#lp").value });
        if (error) { m.textContent = error.message; return; }
        d.remove(); resolve(data.session);
      };
    });
  }

  async function init() {
    if (!cfg.SUPABASE_URL || /YOUR-PROJECT/.test(cfg.SUPABASE_URL)) {
      document.getElementById("app").innerHTML = '<div class="empty">Not configured: set SUPABASE_URL and SUPABASE_ANON_KEY in config.js.</div>';
      return { db: null, user: null };
    }
    sb = supabase.createClient(cfg.SUPABASE_URL, cfg.SUPABASE_ANON_KEY);
    session = (await sb.auth.getSession()).data.session || (await loginScreen());
    sb.auth.onAuthStateChange((ev, s) => { if (ev === "SIGNED_OUT") location.reload(); else if (s) session = s; });
    const out = document.createElement("button");
    out.className = "ghost"; out.textContent = "Sign out";
    out.onclick = () => sb.auth.signOut();
    document.querySelector(".acts").appendChild(out);
    sb.channel("documents-changes").on("postgres_changes", { event: "*", schema: "public", table: T }, notifyAll).subscribe();
    document.addEventListener("visibilitychange", () => { if (!document.hidden) notifyAll(); });
    setInterval(notifyAll, 60000);
    return { db, user };
  }

  window.IdeaLabBackend = { init };
})();
