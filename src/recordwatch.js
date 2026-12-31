/* Record Watch 0.9.0 - see who else has an Oracle APEX record open (APEX 24.1+) */
window.recordWatch = (function (apex, $) {
    "use strict";

    const TEXT = {
        "RECORD_WATCH.EDITING": "Also editing this record: %0",
        "RECORD_WATCH.VIEWING": "Also has this record open: %0",
        "RECORD_WATCH.SELF": "You have this record open in another tab.",
        "RECORD_WATCH.SELF_EDITING": "You are editing this record in another tab.",
        "RECORD_WATCH.MORE": "%0 and %1 more",
        "RECORD_WATCH.SAVED": "%0 saved this record at %1. You are looking at the old version.",
        "RECORD_WATCH.SAVED_SELF": "You saved this record in another tab at %1. This tab shows the old version.",
        "RECORD_WATCH.DELETED": "%0 deleted this record at %1.",
        "RECORD_WATCH.DELETED_SELF": "You deleted this record in another tab at %1.",
        "RECORD_WATCH.RELOAD": "Load new version"
    };
    const MAX_NAMES = 3, MAX_FAILURES = 3;

    let cfg = null, editing = false, busy = false, stopped = false, submitting = false;
    let previousTab = "", failures = 0, lastActive = Date.now(), lastPress = 0, away = false, lastSaved = null, box$ = null, shown = "";

    function msg(key, a, b) {
        const text = apex.lang.hasMessage && apex.lang.hasMessage(key) ? apex.lang.getMessage(key) : TEXT[key];
        return text.replace(/%[01]/g, m => (m === "%0" ? a : b) || "");
    }

    function names(list) {
        const all = list.map(p => p.name);
        const head = all.slice(0, MAX_NAMES).join(", ");
        return all.length > MAX_NAMES ? msg("RECORD_WATCH.MORE", head, String(all.length - MAX_NAMES)) : head;
    }

    function lines(state) {
        const out = [], others = state.others || [], s = state.saved;
        if (s) {
            const at = new Date(s.at).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
            const key = "RECORD_WATCH." + (s.deleted ? "DELETED" : "SAVED") + (s.self ? "_SELF" : "");
            out.push({ text: msg(key, s.name, at), strong: true });
        }
        const people = others.filter(p => !p.self), me = others.find(p => p.self);
        const edit = people.filter(p => p.editing), view = people.filter(p => !p.editing);
        if (edit.length) { out.push({ text: msg("RECORD_WATCH.EDITING", names(edit)), strong: true }); }
        if (view.length) { out.push({ text: msg("RECORD_WATCH.VIEWING", names(view)) }); }
        if (me) { out.push({ text: msg(me.editing ? "RECORD_WATCH.SELF_EDITING" : "RECORD_WATCH.SELF") }); }
        return out;
    }

    function draw(state) {
        const rows = lines(state), canReload = !!(state.saved && !state.saved.deleted);
        const key = JSON.stringify([rows, canReload]);
        if (key === shown) { return; }          // do not announce the same thing again
        shown = key;
        if (!box$) {
            const host$ = $(".t-Dialog-body, .t-Body-contentInner").first();
            box$ = $("<div class='recordwatch' role='status' aria-live='polite'></div>");
            (host$.length ? host$ : $("#wwvFlowForm, body").first()).prepend(box$);
        }
        box$.empty().toggleClass("is-active", rows.length > 0)
            .toggleClass("is-stale", !!state.saved)
            .toggleClass("is-editing", (state.others || []).some(p => p.editing));
        if (rows.length) {
            const text$ = $("<div class='recordwatch-text'></div>").appendTo(box$);
            rows.forEach(r => $(r.strong ? "<strong></strong>" : "<span></span>").text(r.text).appendTo(text$));
            if (canReload) {
                $("<button type='button' class='t-Button'></button>").text(msg("RECORD_WATCH.RELOAD"))
                    .on("click", () => window.location.reload()).appendTo(box$);
            }
        }
        $(document).trigger("recordwatchchange", [state]);
    }

    function call(leaving) {
        return new Promise((resolve, reject) => {
            apex.server.plugin(cfg.ajaxId, { x01: cfg.tabId, x02: editing ? "Y" : "N", x03: leaving ? "Y" : "N", x04: previousTab }, {
                dataType: "json",
                success: r => r && r.ok ? resolve(r) : reject(r),
                error: (xhr, state, err) => reject(err || state)
            });
        });
    }

    // Who is here is no longer known, but a save or delete already seen is still true.
    function stop() {
        stopped = true;
        draw({ saved: lastSaved });
    }

    // Each check keeps the APEX session alive, so checks stop when the user is
    // inactive. Otherwise an unattended screen would never time out.
    async function check() {
        if (!cfg || busy || stopped || submitting) { return; }
        const idle = Date.now() - lastActive > cfg.pauseAfter;
        if (idle && away) { return; }
        busy = true;
        try {
            const state = await call(idle);
            away = idle;
            failures = 0;
            previousTab = "";
            if (state.stop) { stop(); } else { lastSaved = state.saved; draw(state); }
        } catch (e) {
            apex.debug.warn("Record Watch: check failed", e);
            if (++failures >= MAX_FAILURES) { stop(); }
        } finally {
            busy = false;
        }
    }

    // Remembers this browser tab's last page view, so that after a refresh the
    // old view is not mistaken for a second tab.
    function rememberTab() {
        try {
            previousTab = sessionStorage.getItem("recordWatch.tab") || "";
            sessionStorage.setItem("recordWatch.tab", cfg.tabId);
        } catch (e) { /* storage is blocked: the old view expires by itself */ }
    }

    function active() {
        lastActive = Date.now();
        if (away) { away = false; check(); }
    }

    function init(action) {
        if (cfg) { return; }                    // one instance per page
        cfg = {
            ajaxId: action.ajaxIdentifier,
            tabId: action.attribute01,
            pauseAfter: Math.max(1, Number(action.attribute04) || 10) * 60000
        };
        rememberTab();
        $(document).on("mousemove.recordwatch keydown.recordwatch mousedown.recordwatch touchstart.recordwatch scroll.recordwatch", active);
        $(document).on("keydown.recordwatch mousedown.recordwatch touchstart.recordwatch", () => { lastPress = Date.now(); });
        // Values set by the page itself do not count as editing. Pop-up lists change
        // their item by script, so a change right after a key or click does count.
        $(document).on("input.recordwatch change.recordwatch", e => {
            submitting = false;
            const typed = e.originalEvent && e.originalEvent.isTrusted === true;
            if (!editing && (typed || Date.now() - lastPress < 1500)) { editing = true; check(); }
        });
        $(apex.gPageContext$ || document).on("apexbeforepagesubmit.recordwatch", () => { submitting = true; });
        // Browsers slow down timers in hidden tabs, so check as soon as the tab is shown.
        document.addEventListener("visibilitychange", () => {
            if (!document.hidden) { active(); check(); }
        });
        setInterval(check, Math.max(5, Number(action.attribute03) || 15) * 1000);
        check();
    }

    return { init: init, check: check };
})(window.apex, window.apex.jQuery);
