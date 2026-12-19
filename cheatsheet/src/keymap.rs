//! The Voyager board for the `keys` tab, drawn from the local layout cache
//! (`~/code/stream-overlays/voyager-layout.json`, written by
//! voyager-layout-refresh.py after an Oryx compile). Never calls Oryx. If the
//! cache is missing or unreadable there is simply no `keys` tab.

use std::path::PathBuf;

use serde::Deserialize;

pub const TAB: &str = "keys";

#[derive(Debug, Deserialize)]
pub struct Keymap {
    pub title: String,
    pub revision: String,
    pub fetched: i64,
    pub layers: Vec<Layer>,
}

#[derive(Debug, Deserialize)]
pub struct Layer {
    pub n: usize,
    pub name: String,
    pub keys: Vec<Key>,
}

/// One key. `i` is the physical index: 4 rows of 12 (left half then right
/// half), then thumbs 48 49 (left) and 50 51 (right). `x`/`y` are key units.
#[derive(Debug, Deserialize)]
pub struct Key {
    pub i: usize,
    pub x: f32,
    pub y: f32,
    /// What a tap sends; empty = falls through to the base layer.
    pub l: String,
    /// What a hold sends, if anything.
    pub h: String,
}

pub fn load() -> Option<Keymap> {
    let path = std::env::var("CHEAT_KEYMAP").map(PathBuf::from).unwrap_or_else(|_| {
        PathBuf::from(std::env::var("HOME").unwrap_or_default())
            .join("code/stream-overlays/voyager-layout.json")
    });
    let raw = std::fs::read_to_string(path).ok()?;
    let km: Keymap = serde_json::from_str(&raw).ok()?;
    if km.layers.is_empty() {
        return None;
    }
    Some(km)
}

/// "MO 2" → Some(("MO", 2)).
fn switch(label: &str) -> Option<(&str, usize)> {
    let (op, n) = label.split_once(' ')?;
    if !matches!(op, "MO" | "TG" | "TO" | "TT" | "OSL") {
        return None;
    }
    Some((op, n.parse().ok()?))
}

/// A base-layer key that gets you to another layer.
pub struct Via {
    pub i: usize,
    /// What to call the key: "esc", "thumb", "space thumb".
    pub name: String,
    pub hold: bool,
}

/// The base-layer keys that reach `layer`: its MO/TG/… keys, or failing that
/// a key labelled with the layer's own name (STAGE).
pub fn vias(km: &Keymap, layer: &Layer) -> Vec<Via> {
    let mut out = Vec::new();
    if layer.n == 0 {
        return out;
    }
    let base = &km.layers[0];
    for k in &base.keys {
        let mut found = switch(&k.h).filter(|s| s.1 == layer.n);
        let mut name = k.l.clone();
        if found.is_none() {
            found = switch(&k.l).filter(|s| s.1 == layer.n);
            name = String::new();
        }
        let Some((op, _)) = found else { continue };
        if k.i >= 48 {
            name = format!("{name} thumb").trim().to_string();
        }
        out.push(Via { i: k.i, name, hold: op == "MO" });
    }
    if out.is_empty() {
        for k in &base.keys {
            if k.l.eq_ignore_ascii_case(&layer.name) {
                out.push(Via { i: k.i, name: k.l.clone(), hold: false });
            }
        }
    }
    out
}

/// What to print on the via key itself: "hold", or the key's own name.
pub fn via_mark(via: &Via) -> String {
    if via.hold {
        return "hold".into();
    }
    via.name.clone()
}

/// "hold esc / thumb", or "" for the base layer.
pub fn via_text(vias: &[Via]) -> String {
    let Some(first) = vias.first() else { return String::new() };
    let mut verb = "via";
    if first.hold {
        verb = "hold";
    }
    let names: Vec<&str> = vias.iter().map(|v| v.name.as_str()).collect();
    format!("{verb} {}", names.join(" / "))
}

/// "EJ 0.0.10 · rev Ee6omZ · cached 2026-12-07"
pub fn caption(km: &Keymap) -> String {
    format!("{} · rev {} · cached {}", km.title, km.revision, ymd(km.fetched))
}

/// Epoch seconds → UTC YYYY-MM-DD (days-to-civil, no date crate).
fn ymd(epoch: i64) -> String {
    let z = epoch.div_euclid(86400) + 719468;
    let era = z.div_euclid(146097);
    let doe = z.rem_euclid(146097);
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let mut month = mp + 3;
    let mut year = yoe + era * 400;
    if mp >= 10 {
        month = mp - 9;
        year += 1;
    }
    format!("{year:04}-{month:02}-{day:02}")
}

/// A key's two text lines: the tap label and what sits under it. A hold goes
/// underneath; without one, a long label wraps at its space ("zoom pane").
/// The bool says the second line is a hold (drawn dimmer), not a wrap.
pub fn two_lines(k: &Key, fit: usize) -> (String, String, bool) {
    if !k.h.is_empty() {
        return (k.l.clone(), k.h.clone(), true);
    }
    if k.l.chars().count() > fit {
        if let Some((a, b)) = k.l.split_once(' ') {
            return (a.to_string(), b.to_string(), false);
        }
    }
    (k.l.clone(), String::new(), false)
}

// ── HTML (the panel) ────────────────────────────────────────────────────

const U: f32 = 46.0; // px per key unit

fn esc(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

fn font_size(s: &str) -> u32 {
    match s.chars().count() {
        0..=1 => 18,
        2..=3 => 14,
        4..=6 => 12,
        7 => 10,
        _ => 9,
    }
}

fn board_svg(layer: &Layer, vias: &[Via]) -> String {
    let mut out = format!(
        "    <svg viewBox=\"0 0 {} {}\" role=\"img\" aria-label=\"{} layer\">\n",
        16.0 * U,
        6.0 * U,
        esc(&layer.name)
    );
    for k in &layer.keys {
        let cx = (k.x + 0.5) * U;
        let cy = (k.y + 0.5) * U;
        if let Some(via) = vias.iter().find(|v| v.i == k.i) {
            out.push_str(&format!(
                "      <circle class=\"ring\" cx=\"{cx}\" cy=\"{cy}\" r=\"19\"/>\
<text class=\"via\" x=\"{cx}\" y=\"{cy}\" font-size=\"10\">{}</text>\n",
                esc(&via_mark(via))
            ));
            continue;
        }
        let (top, under, is_hold) = two_lines(k, 6);
        if top.is_empty() {
            out.push_str(&format!(
                "      <circle class=\"dot\" cx=\"{cx}\" cy=\"{cy}\" r=\"1.6\"/>\n"
            ));
            continue;
        }
        let mut ty = cy;
        let mut size = font_size(&top);
        if !under.is_empty() {
            ty = cy - 10.0;
            let mut class = "";
            if is_hold {
                class = " class=\"sub\"";
            } else {
                // a wrapped label: both lines the same size
                size = font_size(&top).min(font_size(&under)).min(12);
            }
            let mut under_size = size;
            if is_hold {
                // holds are the easy ones to forget: a lone ⌘ ⌥ ⌃ ⇧ draws big
                under_size = 12;
                if under.chars().count() <= 2 {
                    under_size = 19;
                }
            }
            out.push_str(&format!(
                "      <text{class} x=\"{cx}\" y=\"{}\" font-size=\"{under_size}\">{}</text>\n",
                cy + 11.0,
                esc(&under)
            ));
        }
        out.push_str(&format!(
            "      <text x=\"{cx}\" y=\"{ty}\" font-size=\"{size}\">{}</text>\n",
            esc(&top)
        ));
    }
    out.push_str("    </svg>\n");
    out
}

/// One full-width card per layer, for the panel's `keys` tab.
pub fn html(km: &Keymap) -> String {
    let mut out = format!(
        "<h2 class=\"g\" data-group=\"{TAB}\">{TAB} <span class=\"sub\">{}</span></h2>\n",
        esc(&caption(km))
    );
    out.push_str("<div class=\"boards\">\n");
    for layer in &km.layers {
        let vias = vias(km, layer);
        let mut how = via_text(&vias);
        if !how.is_empty() {
            how = format!(" <span class=\"how\">{}</span>", esc(&how));
        }
        out.push_str(&format!(
            "<details class=\"board\" open data-open=\"1\" data-group=\"{TAB}\">\n  \
<summary>{} · {}{how}</summary>\n  <div class=\"c\">\n",
            layer.n,
            esc(&layer.name)
        ));
        out.push_str(&board_svg(layer, &vias));
        if layer.n == 0 {
            out.push_str(&format!("    <div class=\"o\">{}</div>\n", esc(&caption(km))));
        }
        out.push_str("  </div>\n</details>\n\n");
    }
    out.push_str("</div>\n");
    out
}
