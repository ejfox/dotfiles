//! The terminal cheatsheet — a reader-focused, scrollable, searchable view of
//! the same cheatsheet.toml that drives the Hammerspoon panel.

use std::io::{self, Stdout};
use std::time::Duration;

use crossterm::event::{
    self, Event, KeyCode, KeyEvent, KeyEventKind, KeyModifiers,
};
use crossterm::terminal::{
    disable_raw_mode, enable_raw_mode, EnterAlternateScreen, LeaveAlternateScreen,
};
use crossterm::{execute, cursor};
use ratatui::prelude::*;
use ratatui::widgets::Paragraph;

use crate::inline::{self, Seg};
use crate::keymap::{self, Keymap};
use crate::model::{Item, Section, Sheet};

// ── vulpes palette ──────────────────────────────────────────────────────
const BASE: Color = Color::Rgb(255, 77, 141); // pink
const TEAL: Color = Color::Rgb(123, 240, 249);
const GOLD: Color = Color::Rgb(255, 212, 137);
const FG: Color = Color::Rgb(242, 207, 223);
const DESC: Color = Color::Rgb(170, 150, 165);
const HLDESC: Color = Color::Rgb(120, 205, 215);
const FAINT: Color = Color::Rgb(84, 72, 80);
const BADGE: Color = Color::Rgb(150, 120, 135);

const KEYCOL_MAX: usize = 18;
// masonry columns, mirroring the HTML panel: narrow columns keep the key→desc
// gap tight so right-aligned descriptions stay readable.
const COL_IDEAL: usize = 38; // preferred per-column content width
const COL_MIN: usize = 30;
const COL_MAX: usize = 48; // keep columns narrow so right-aligned descs stay tight
const COL_GAP: usize = 3;

/// Non-interactive render of the TUI content to plain text (for testing /
/// piping / previewing). Exercises the same build_lines path the TUI uses.
pub fn dump(sheet: &Sheet, width: usize, filter: &str, query: &str) -> String {
    compose(sheet, filter, query, width)
        .iter()
        .map(|line| {
            line.spans
                .iter()
                .map(|s| s.content.as_ref())
                .collect::<String>()
        })
        .collect::<Vec<_>>()
        .join("\n")
}

pub fn run(sheet: &Sheet) -> io::Result<()> {
    let mut term = setup()?;
    let res = App::new(sheet).run(&mut term);
    teardown(&mut term)?;
    res
}

fn setup() -> io::Result<Terminal<CrosstermBackend<Stdout>>> {
    enable_raw_mode()?;
    let mut out = io::stdout();
    execute!(out, EnterAlternateScreen, cursor::Hide)?;
    Terminal::new(CrosstermBackend::new(out))
}

fn teardown(term: &mut Terminal<CrosstermBackend<Stdout>>) -> io::Result<()> {
    disable_raw_mode()?;
    execute!(term.backend_mut(), LeaveAlternateScreen, cursor::Show)?;
    term.show_cursor()
}

struct App<'a> {
    sheet: &'a Sheet,
    tabs: Vec<String>, // meta.groups + "all"
    tab: usize,        // index into tabs
    query: String,
    searching: bool,
    offset: usize,
    // cache
    lines: Vec<Line<'static>>,
    cache_key: (u16, usize, String),
}

impl<'a> App<'a> {
    fn new(sheet: &'a Sheet) -> Self {
        App {
            sheet,
            tabs: sheet.meta.tabs(),
            tab: 0,
            query: String::new(),
            searching: false,
            offset: 0,
            lines: Vec::new(),
            cache_key: (0, usize::MAX, String::new()),
        }
    }

    fn run(&mut self, term: &mut Terminal<CrosstermBackend<Stdout>>) -> io::Result<()> {
        loop {
            term.draw(|f| self.draw(f))?;
            if !event::poll(Duration::from_millis(200))? {
                continue;
            }
            if let Event::Key(key) = event::read()? {
                if key.kind == KeyEventKind::Release {
                    continue;
                }
                if self.handle(key) {
                    return Ok(());
                }
            }
        }
    }

    /// returns true to quit
    fn handle(&mut self, key: KeyEvent) -> bool {
        let ctrl = key.modifiers.contains(KeyModifiers::CONTROL);
        if self.searching {
            match key.code {
                KeyCode::Esc => {
                    self.query.clear();
                    self.searching = false;
                    self.offset = 0;
                }
                KeyCode::Enter => self.searching = false,
                KeyCode::Backspace => {
                    self.query.pop();
                    self.offset = 0;
                }
                KeyCode::Char(c) => {
                    self.query.push(c);
                    self.offset = 0;
                }
                _ => {}
            }
            return false;
        }

        match key.code {
            // esc with a kept search clears it first; a second esc quits
            KeyCode::Esc if !self.query.is_empty() => {
                self.query.clear();
                self.offset = 0;
            }
            KeyCode::Char('q') | KeyCode::Esc => return true,
            KeyCode::Char('c') if ctrl => return true,
            KeyCode::Char('j') | KeyCode::Down => self.scroll(1),
            KeyCode::Char('k') | KeyCode::Up => self.scroll(-1),
            KeyCode::Char('d') if ctrl => self.scroll(10),
            KeyCode::Char('u') if ctrl => self.scroll(-10),
            KeyCode::Char(' ') | KeyCode::PageDown => self.scroll(20),
            KeyCode::Char('b') | KeyCode::PageUp => self.scroll(-20),
            KeyCode::Char('g') | KeyCode::Home => self.offset = 0,
            KeyCode::Char('G') | KeyCode::End => self.offset = usize::MAX,
            KeyCode::Char('/') => {
                self.searching = true;
                self.query.clear();
                self.offset = 0;
            }
            KeyCode::Char(c @ '1'..='9') => self.set_tab(c as usize - '1' as usize),
            KeyCode::Tab => self.set_tab((self.tab + 1) % self.tabs.len()),
            KeyCode::BackTab => self.set_tab((self.tab + self.tabs.len() - 1) % self.tabs.len()),
            KeyCode::Char('a') => self.set_tab_named("all"),
            KeyCode::Char('n') => self.set_tab_named("nvim"),
            KeyCode::Char('l') => self.set_tab_named("git"),
            _ => {}
        }
        false
    }

    fn set_tab(&mut self, i: usize) {
        if i < self.tabs.len() {
            self.tab = i;
            self.offset = 0;
        }
    }

    fn set_tab_named(&mut self, name: &str) {
        if let Some(i) = self.tabs.iter().position(|t| t == name) {
            self.set_tab(i);
        }
    }

    fn filter(&self) -> &str {
        &self.tabs[self.tab]
    }

    fn scroll(&mut self, delta: i64) {
        let cur = self.offset as i64;
        self.offset = (cur + delta).max(0) as usize;
    }

    fn draw(&mut self, f: &mut Frame) {
        let area = f.area();
        let chunks = Layout::vertical([
            Constraint::Length(1), // title bar
            Constraint::Min(1),    // body
            Constraint::Length(1), // status
        ])
        .split(area);

        let body_w = chunks[1].width;
        let body_h = chunks[1].height as usize;

        self.ensure_lines(body_w);

        // clamp offset
        let max_off = self.lines.len().saturating_sub(body_h);
        if self.offset > max_off {
            self.offset = max_off;
        }

        // title bar
        let title = &self.sheet.meta.title;
        let mut bar_spans = vec![Span::styled(
            format!(" {} ", title),
            Style::default().fg(Color::Black).bg(BASE).bold(),
        )];
        for (i, t) in self.tabs.iter().enumerate() {
            let style = if i == self.tab {
                Style::default().fg(TEAL).bold()
            } else {
                Style::default().fg(BADGE)
            };
            bar_spans.push(Span::styled(format!("  {}{}", i + 1, t), style));
        }
        let bar = Line::from(bar_spans);
        f.render_widget(Paragraph::new(bar), chunks[0]);

        // body slice
        let end = (self.offset + body_h).min(self.lines.len());
        let visible: Vec<Line> = self.lines[self.offset..end].to_vec();
        f.render_widget(Paragraph::new(visible), chunks[1]);

        // status bar
        let pct = if self.lines.len() <= body_h {
            100
        } else {
            (self.offset * 100) / max_off.max(1)
        };
        let status = if self.searching || !self.query.is_empty() {
            Line::from(vec![
                Span::styled(" /", Style::default().fg(TEAL).bold()),
                Span::styled(
                    format!("{}", self.query),
                    Style::default().fg(FG),
                ),
                Span::styled(
                    if self.searching { "▏" } else { "" },
                    Style::default().fg(TEAL),
                ),
                Span::styled(
                    "   esc clear · enter keep",
                    Style::default().fg(FAINT),
                ),
            ])
        } else {
            Line::from(vec![
                Span::styled(
                    format!(" {:>3}% ", pct),
                    Style::default().fg(Color::Black).bg(FAINT),
                ),
                Span::styled(
                    "   j/k scroll · / search (all tabs) · 1-9 or tab = switch · q quit",
                    Style::default().fg(FAINT),
                ),
            ])
        };
        f.render_widget(Paragraph::new(status), chunks[2]);
    }

    fn ensure_lines(&mut self, width: u16) {
        let key = (width, self.tab, self.query.clone());
        if key == self.cache_key && !self.lines.is_empty() {
            return;
        }
        self.lines = compose(self.sheet, self.filter(), &self.query, width as usize);
        self.cache_key = key;
    }
}

// ── line building ───────────────────────────────────────────────────────

fn group_visible(section: &Section, filter: &str) -> bool {
    filter == "all" || section.group == filter || section.live.is_some()
}

fn kbd_color(tone: &str, hl: bool) -> Color {
    if hl {
        return TEAL;
    }
    match tone {
        "primary" => BASE,
        "accent" => TEAL,
        "gold" => GOLD,
        "prose" => DESC,
        _ => FG,
    }
}

fn title_color(tone: &str) -> Color {
    match tone {
        "primary" => BASE,
        "accent" => TEAL,
        "gold" => GOLD,
        _ => FG,
    }
}

/// Compose the full view: build each section as a block, pack the blocks into
/// balanced masonry columns, and stitch the columns side by side into lines.
fn compose(sheet: &Sheet, filter: &str, query: &str, total_width: usize) -> Vec<Line<'static>> {
    let total_width = total_width.max(24);
    let ncols = ((total_width + COL_GAP) / (COL_IDEAL + COL_GAP)).clamp(1, 4);
    let colw = ((total_width - COL_GAP * (ncols - 1)) / ncols).clamp(COL_MIN, COL_MAX);
    let cw = colw.saturating_sub(2).max(14); // inner width after the 2-col gutter
    let q = query.to_lowercase();

    // the keys tab is one full-width board per layer, not masonry cards
    if q.is_empty() && filter == keymap::TAB {
        if let Some(km) = &sheet.keymap {
            return board_lines(km, total_width);
        }
    }

    let mut blocks: Vec<Vec<Line<'static>>> = Vec::new();
    for s in &sheet.sections {
        // a search looks across every tab; otherwise show the current one
        if q.is_empty() && !group_visible(s, filter) {
            continue;
        }
        if !q.is_empty() && !section_matches(s, &q) {
            continue;
        }
        let mut b = build_block(s, cw, &q);
        b.push(Line::from("")); // gap between stacked blocks
        blocks.push(b);
    }
    if blocks.is_empty() {
        return vec![Line::from(Span::styled(
            "  no matches",
            Style::default().fg(FAINT),
        ))];
    }

    let cols = distribute(blocks, ncols);
    let maxlen = cols.iter().map(|c| c.len()).max().unwrap_or(0);
    let mut composed: Vec<Line<'static>> = Vec::with_capacity(maxlen);
    for r in 0..maxlen {
        let mut spans: Vec<Span<'static>> = Vec::new();
        for (i, col) in cols.iter().enumerate() {
            let last = i + 1 == cols.len();
            if i > 0 {
                spans.push(Span::raw(" ".repeat(COL_GAP)));
            }
            match col.get(r) {
                Some(line) => {
                    let w = line_width(line);
                    spans.extend(line.spans.iter().cloned());
                    if !last && w < colw {
                        spans.push(Span::raw(" ".repeat(colw - w)));
                    }
                }
                None => {
                    if !last {
                        spans.push(Span::raw(" ".repeat(colw)));
                    }
                }
            }
        }
        composed.push(Line::from(spans));
    }
    composed
}

// ── keys tab: the Voyager board ─────────────────────────────────────────

/// `s` centered in a cell `w` wide, cut to fit.
fn cell(s: &str, w: usize) -> String {
    let cut: String = s.chars().take(w).collect();
    let pad = w - cut.chars().count();
    let left = pad / 2;
    format!("{}{}{}", " ".repeat(left), cut, " ".repeat(pad - left))
}

/// Every layer as a grid: two text lines per key (tap, then hold or the rest
/// of a long label), the halves split by a gap, thumbs on their own row.
/// Teal marks the base keys that get you to the layer.
fn board_lines(km: &Keymap, width: usize) -> Vec<Line<'static>> {
    const GAP: usize = 3;
    let cw = (width.saturating_sub(2 + GAP) / 12).clamp(5, 10);
    let fit = cw;
    let faint = Style::default().fg(FAINT);
    let mut out = vec![Line::from(Span::styled(format!("  {}", keymap::caption(km)), faint))];

    for layer in &km.layers {
        let vias = keymap::vias(km, layer);
        out.push(Line::from(""));
        out.push(Line::from(vec![
            Span::styled("▌ ", Style::default().fg(FG)),
            Span::styled(
                format!("{} · {}", layer.n, layer.name.to_uppercase()),
                Style::default().fg(FG).bold(),
            ),
            Span::styled(
                format!("   {}", keymap::via_text(&vias)),
                Style::default().fg(TEAL),
            ),
        ]));

        // rows 0-3 are 12 keys each; row 4 is the thumbs under the inner columns
        for row in 0..5 {
            let mut top = vec![Span::raw("  ")];
            let mut under = vec![Span::raw("  ")];
            for col in 0..12 {
                if col == 6 {
                    top.push(Span::raw(" ".repeat(GAP)));
                    under.push(Span::raw(" ".repeat(GAP)));
                }
                let mut index = Some(row * 12 + col);
                if row == 4 {
                    index = match col {
                        4 => Some(48),
                        5 => Some(49),
                        6 => Some(50),
                        7 => Some(51),
                        _ => None,
                    };
                }
                let key = index.and_then(|i| layer.keys.iter().find(|k| k.i == i));
                let Some(k) = key else {
                    top.push(Span::raw(" ".repeat(cw)));
                    under.push(Span::raw(" ".repeat(cw)));
                    continue;
                };
                if let Some(via) = vias.iter().find(|v| v.i == k.i) {
                    let teal = Style::default().fg(TEAL).bold();
                    top.push(Span::styled(cell(&keymap::via_mark(via), cw), teal));
                    under.push(Span::raw(" ".repeat(cw)));
                    continue;
                }
                let (mut a, mut b, is_hold) = keymap::two_lines(k, fit);
                let mut under_color = FG;
                if is_hold {
                    under_color = BASE; // pink = what a hold sends
                }
                if a.is_empty() {
                    top.push(Span::styled(cell("·", cw), faint));
                    under.push(Span::raw(" ".repeat(cw)));
                    continue;
                }
                // one long word with nothing under it wraps onto the second line
                let len = a.chars().count();
                if b.is_empty() && len > fit {
                    let half = len.div_ceil(2);
                    b = a.chars().skip(half).collect();
                    a = a.chars().take(half).collect();
                }
                top.push(Span::styled(cell(&a, cw), Style::default().fg(FG)));
                under.push(Span::styled(cell(&b, cw), Style::default().fg(under_color)));
            }
            out.push(Line::from(top));
            // skip the second line when no key in the row uses it
            if under.iter().any(|s| !s.content.trim().is_empty()) {
                out.push(Line::from(under));
            }
        }
    }
    out
}

/// Pack section blocks into `ncols` balanced columns, preserving order.
fn distribute(blocks: Vec<Vec<Line<'static>>>, ncols: usize) -> Vec<Vec<Line<'static>>> {
    if ncols <= 1 {
        return vec![blocks.into_iter().flatten().collect()];
    }
    let total: usize = blocks.iter().map(|b| b.len()).sum();
    let target = total.div_ceil(ncols);
    let mut cols: Vec<Vec<Line<'static>>> = vec![Vec::new(); ncols];
    let mut ci = 0;
    for b in blocks {
        // move to the next column once this one has (roughly) its share
        if ci + 1 < ncols && !cols[ci].is_empty() && cols[ci].len() + b.len() / 2 >= target {
            ci += 1;
        }
        cols[ci].extend(b);
    }
    cols
}

fn line_width(line: &Line) -> usize {
    line.spans.iter().map(|s| s.content.chars().count()).sum()
}

/// Build one section as a column block: header, then table rows / prose.
fn build_block(s: &Section, cw: usize, q: &str) -> Vec<Line<'static>> {
    let mut out: Vec<Line<'static>> = Vec::new();

    // header — colored bar, uppercase title, dim badge
    let tcol = title_color(&s.tone);
    let mut hspans = vec![
        Span::styled("▌ ", Style::default().fg(tcol)),
        Span::styled(s.title.to_uppercase(), Style::default().fg(tcol).bold()),
    ];
    if let Some(app) = &s.live {
        hspans.push(Span::styled(
            format!("  ● {app} open"),
            Style::default().fg(tcol),
        ));
    }
    out.push(Line::from(hspans));

    // per-section key column width so keys share one left rail
    let kw = s
        .body
        .iter()
        .filter_map(|it| match it {
            Item::Binding { k, .. } => Some(k.chars().count()),
            _ => None,
        })
        .max()
        .unwrap_or(0)
        .min(KEYCOL_MAX);
    // command card (most keys are shell commands): no key rail, so every row
    // stacks — the same rule `cheat gen` applies to the HTML panel.
    let key_lens: Vec<usize> = s
        .body
        .iter()
        .filter_map(|it| match it {
            Item::Binding { k, .. } => Some(k.chars().count()),
            _ => None,
        })
        .collect();
    let long_keys = key_lens.iter().filter(|n| **n > 10).count();
    let kw = if long_keys * 2 > key_lens.len() { 0 } else { kw };

    for item in &s.body {
        match item {
            Item::Binding { k, d, hl } => {
                if !q.is_empty() {
                    let hay = format!(
                        "{} {}",
                        k.to_lowercase(),
                        d.as_deref().unwrap_or("").to_lowercase()
                    );
                    if !hay.contains(q) && !s.title.to_lowercase().contains(q) {
                        continue;
                    }
                }
                push_binding(&mut out, k, d.as_deref(), *hl, &s.tone, kw, cw);
            }
            Item::KeylessDesc { d } => {
                for l in wrap_str(d, cw) {
                    let pad = cw.saturating_sub(l.chars().count());
                    out.push(Line::from(vec![
                        Span::raw(" ".repeat(2 + pad)),
                        Span::styled(l, Style::default().fg(DESC)),
                    ]));
                }
            }
            Item::Div { .. } => {
                if q.is_empty() {
                    push_blank(&mut out);
                }
            }
            Item::Label { lbl } => {
                push_blank(&mut out);
                out.push(Line::from(vec![
                    Span::raw("  "),
                    Span::styled(
                        lbl.to_uppercase(),
                        Style::default().fg(BASE).add_modifier(Modifier::DIM),
                    ),
                ]));
            }
            Item::Note { n } => push_prose(&mut out, n, 0, DESC, cw),
            Item::Foot { o } => push_foot(&mut out, o, cw),
            Item::Strat { strat, steps } => {
                push_blank(&mut out);
                out.push(Line::from(vec![
                    Span::raw("  "),
                    Span::styled(strat.to_uppercase(), Style::default().fg(TEAL).bold()),
                ]));
                for step in steps {
                    push_prose(&mut out, step, 2, DESC, cw);
                }
            }
        }
    }
    out
}

/// Push a blank line, but never two in a row — keeps a steady vertical rhythm.
fn push_blank(out: &mut Vec<Line<'static>>) {
    let last_blank = out
        .last()
        .map(|l| l.spans.iter().all(|s| s.content.trim().is_empty()))
        .unwrap_or(true);
    if !last_blank {
        out.push(Line::from(""));
    }
}

fn section_matches(s: &Section, q: &str) -> bool {
    if q.is_empty() {
        return true;
    }
    if s.title.to_lowercase().contains(q) {
        return true;
    }
    s.body.iter().any(|it| match it {
        Item::Binding { k, d, .. } => {
            k.to_lowercase().contains(q)
                || d.as_deref().unwrap_or("").to_lowercase().contains(q)
        }
        Item::KeylessDesc { d } => d.to_lowercase().contains(q),
        Item::Note { n } => n.to_lowercase().contains(q),
        Item::Foot { o } => o.to_lowercase().contains(q),
        Item::Label { lbl } => lbl.to_lowercase().contains(q),
        Item::Strat { strat, steps } => {
            strat.to_lowercase().contains(q)
                || steps.iter().any(|s| s.to_lowercase().contains(q))
        }
        Item::Div { .. } => false,
    })
}

fn push_binding(
    out: &mut Vec<Line<'static>>,
    k: &str,
    d: Option<&str>,
    hl: bool,
    tone: &str,
    kw: usize,
    cw: usize,
) {
    let kcol = kbd_color(tone, hl);
    let dcol = if hl { HLDESC } else { DESC };
    let key_disp = k.chars().count();

    // highlighted (daily-driver) rows get a teal change-bar in the left gutter;
    // everything else shares the same 2-col gutter so all keys line up.
    let gutter = if hl {
        Span::styled("▏ ", Style::default().fg(TEAL))
    } else {
        Span::raw("  ")
    };

    let desc = d.unwrap_or("");
    if desc.is_empty() {
        out.push(Line::from(vec![
            gutter,
            Span::styled(k.to_string(), Style::default().fg(kcol).bold()),
        ]));
        return;
    }

    let gap = 2;

    // a key too long for the key rail (a shell command): stack it. The key
    // wraps inside the column, the description sits under it, indented.
    if key_disp > kw {
        for (i, kl) in wrap_str(k, cw).into_iter().enumerate() {
            let lead = if i == 0 { gutter.clone() } else { Span::raw("  ") };
            out.push(Line::from(vec![
                lead,
                Span::styled(kl, Style::default().fg(kcol).bold()),
            ]));
        }
        for dl in wrap_str(desc, cw.saturating_sub(gap).max(6)) {
            out.push(Line::from(vec![
                Span::raw(" ".repeat(2 + gap)),
                Span::styled(dl, Style::default().fg(dcol)),
            ]));
        }
        return;
    }

    // table logic, same as the HTML panel: key on the left rail, description
    // LEFT-aligned at one x for the whole card, wrapping ragged-right.
    let desc_field = cw.saturating_sub(kw + gap).max(6);
    let dlines = wrap_str(desc, desc_field);
    let first = dlines.first().cloned().unwrap_or_default();
    out.push(Line::from(vec![
        gutter,
        Span::styled(k.to_string(), Style::default().fg(kcol).bold()),
        Span::raw(" ".repeat(kw - key_disp + gap)),
        Span::styled(first, Style::default().fg(dcol)),
    ]));
    for cont in dlines.iter().skip(1) {
        out.push(Line::from(vec![
            Span::raw(" ".repeat(2 + kw + gap)),
            Span::styled(cont.clone(), Style::default().fg(dcol)),
        ]));
    }
}

fn push_foot(out: &mut Vec<Line<'static>>, text: &str, cw: usize) {
    let runs = segs_to_runs(text, DESC);
    let wrapped = wrap_runs(&runs, cw.saturating_sub(2));
    for (i, mut line) in wrapped.into_iter().enumerate() {
        let prefix = if i == 0 {
            Span::styled("  ↳ ", Style::default().fg(BASE).add_modifier(Modifier::DIM))
        } else {
            Span::raw("    ")
        };
        line.insert(0, prefix);
        out.push(Line::from(line));
    }
}

fn push_prose(out: &mut Vec<Line<'static>>, text: &str, sub: usize, base: Color, cw: usize) {
    let runs = segs_to_runs(text, base);
    let wrapped = wrap_runs(&runs, cw.saturating_sub(sub));
    for mut line in wrapped {
        line.insert(0, Span::raw(" ".repeat(2 + sub)));
        out.push(Line::from(line));
    }
}

/// Convert inline segments to styled runs for wrapping.
fn segs_to_runs(text: &str, base: Color) -> Vec<(Color, Modifier, String)> {
    inline::parse(text)
        .into_iter()
        .map(|seg| match seg {
            Seg::Text(t) => (base, Modifier::empty(), t),
            Seg::Kbd(t) => (TEAL, Modifier::empty(), t),
            Seg::Em(t) => (TEAL, Modifier::empty(), t),
            Seg::Bold(t) => (FG, Modifier::BOLD, t),
        })
        .collect()
}

/// Greedy word-wrap over styled runs. A "word" may span multiple style runs
/// (e.g. bold `R` + normal `eset)`), so we flatten to styled chars, split on
/// spaces, and never break inside a word — that keeps `**R**eset` intact.
fn wrap_runs(runs: &[(Color, Modifier, String)], width: usize) -> Vec<Vec<Span<'static>>> {
    let width = width.max(8);

    // 1. flatten runs into styled chars
    let mut chars: Vec<(char, Style)> = Vec::new();
    for (color, modi, text) in runs {
        let style = Style::default().fg(*color).add_modifier(*modi);
        for c in text.chars() {
            chars.push((c, style));
        }
    }

    // 2. split into words on spaces (runs of spaces collapse to one)
    let mut words: Vec<Vec<(char, Style)>> = Vec::new();
    let mut word: Vec<(char, Style)> = Vec::new();
    for (c, st) in chars {
        if c == ' ' {
            if !word.is_empty() {
                words.push(std::mem::take(&mut word));
            }
        } else {
            word.push((c, st));
        }
    }
    if !word.is_empty() {
        words.push(word);
    }

    // 3. greedily pack words into lines, coalescing same-style char runs
    let mut lines: Vec<Vec<Span<'static>>> = Vec::new();
    let mut cur: Vec<Span<'static>> = Vec::new();
    let mut col = 0usize;
    for w in &words {
        let wlen = w.len();
        if col > 0 && col + 1 + wlen > width {
            lines.push(std::mem::take(&mut cur));
            col = 0;
        }
        if col > 0 {
            cur.push(Span::raw(" "));
            col += 1;
        }
        cur.extend(coalesce(w));
        col += wlen;
    }
    if !cur.is_empty() {
        lines.push(cur);
    }
    if lines.is_empty() {
        lines.push(vec![Span::raw("")]);
    }
    lines
}

/// Merge consecutive equal-style chars into styled spans.
fn coalesce(word: &[(char, Style)]) -> Vec<Span<'static>> {
    let mut spans: Vec<Span<'static>> = Vec::new();
    let mut buf = String::new();
    let mut cur_style: Option<Style> = None;
    for (c, st) in word {
        if Some(*st) != cur_style {
            if let Some(s) = cur_style {
                spans.push(Span::styled(std::mem::take(&mut buf), s));
            }
            cur_style = Some(*st);
        }
        buf.push(*c);
    }
    if let Some(s) = cur_style {
        spans.push(Span::styled(buf, s));
    }
    spans
}

/// Plain greedy word-wrap.
fn wrap_str(s: &str, width: usize) -> Vec<String> {
    let width = width.max(8);
    let mut lines = Vec::new();
    let mut cur = String::new();
    for word in s.split(' ') {
        let wlen = word.chars().count();
        let clen = cur.chars().count();
        if clen + (if clen > 0 { 1 } else { 0 }) + wlen > width && clen > 0 {
            lines.push(std::mem::take(&mut cur));
            cur.push_str(word);
        } else {
            if !cur.is_empty() {
                cur.push(' ');
            }
            cur.push_str(word);
        }
    }
    if !cur.is_empty() {
        lines.push(cur);
    }
    if lines.is_empty() {
        lines.push(String::new());
    }
    lines
}
