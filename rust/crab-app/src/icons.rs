//! The app's icon set: lucide-style 16-unit glyphs drawn in `currentColor`.
//!
//! The CHS web kit uses lucide; these are the handful the desktop chrome needs, kept local so the
//! app has no runtime icon dependency.

use rune::Icon;

pub static CHEVRON_LEFT: Icon = Icon {
    name: "chevron-left",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M10 3.5 5.5 8l4.5 4.5"/></g>"#,
};

pub static CHEVRON_RIGHT: Icon = Icon {
    name: "chevron-right",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M6 3.5 10.5 8 6 12.5"/></g>"#,
};

pub static RELOAD: Icon = Icon {
    name: "reload",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M13 8a5 5 0 1 1-1.6-3.7"/><path d="M13 2.6V5h-2.4"/></g>"#,
};

pub static STAR: Icon = Icon {
    name: "star",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="m8 2.4 1.7 3.6 3.9.6-2.8 2.8.7 3.9L8 11.5l-3.5 1.8.7-3.9-2.8-2.8 3.9-.6z"/></g>"#,
};

pub static PLUS: Icon = Icon {
    name: "plus",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M8 3v10M3 8h10"/></g>"#,
};

pub static DOC: Icon = Icon {
    name: "doc",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M4 2.5h5l3 3v8H4z"/><path d="M9 2.5v3h3"/></g>"#,
};

pub static CLOCK: Icon = Icon {
    name: "clock",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="5.5"/><path d="M8 4.8V8l2.2 1.3"/></g>"#,
};

pub static DOWNLOAD: Icon = Icon {
    name: "download",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M8 2.6v7"/><path d="m5 6.8 3 3 3-3"/><path d="M3 12.6h10"/></g>"#,
};

pub static BOOK: Icon = Icon {
    name: "book",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M3 3h4a2 2 0 0 1 2 2v8a2 2 0 0 0-2-2H3z"/><path d="M13 3H9a2 2 0 0 0-2 2v8a2 2 0 0 1 2-2h4z"/></g>"#,
};

pub static CLOSE: Icon = Icon {
    name: "close",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M4 4l8 8M12 4l-8 8"/></g>"#,
};

pub static SEND: Icon = Icon {
    name: "send",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M8 13V3"/><path d="M4.5 6.5 8 3l3.5 3.5"/></g>"#,
};

pub static PANEL: Icon = Icon {
    name: "panel",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><rect x="2.5" y="3" width="11" height="10" rx="2"/><path d="M10 3v10"/></g>"#,
};

pub static CLAW: Icon = Icon {
    name: "claw",
    view: 16.0,
    body: r#"<g fill="currentColor"><path d="M8 6.8 6.2 1.4C4.6 1.8 3.6 3 3.4 4.8 3 7.8 4 10.6 6 12 7.6 13.2 9.8 13 11.2 11.8 13 10.2 13.6 7.2 13.2 4.8 13 3 11.8 2 10.4 1.4L8.8 6.6Z"/><path d="M6 12.2 4 15.4" fill="none" stroke="currentColor" stroke-width="3.4" stroke-linecap="round"/></g>"#,
};

/// A tack: this tab stays at the top of its list.
pub static PIN: Icon = Icon {
    name: "pin",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><path d="M8 1.8v3.4"/><path d="M4.9 5.2h6.2l-.9 3.4H5.8z"/><path d="M8 8.6v5.6"/></g>"#,
};

/// A pencil: rename in place.
pub static RENAME: Icon = Icon {
    name: "rename",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M10.8 2.7a1.6 1.6 0 0 1 2.5 2.5L5.4 13.1l-3 .7.7-3z"/></g>"#,
};

pub static MORE: Icon = Icon {
    name: "more",
    view: 16.0,
    body: r#"<g fill="currentColor"><circle cx="3.5" cy="8" r="1.2"/><circle cx="8" cy="8" r="1.2"/><circle cx="12.5" cy="8" r="1.2"/></g>"#,
};

pub static SETTINGS: Icon = Icon {
    name: "settings",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M6.7 2.5h2.6l.4 1.6 1.5.9 1.5-.7 1.3 2.3-1.2 1v1.8l1.2 1-1.3 2.3-1.5-.7-1.5.9-.4 1.6H6.7l-.4-1.6-1.5-.9-1.5.7-1.3-2.3 1.2-1V6.6l-1.2-1 1.3-2.3 1.5.7 1.5-.9z"/><circle cx="8" cy="8" r="2"/></g>"#,
};

pub static CRAB: Icon = Icon {
    name: "crab",
    view: 16.0,
    body: r#"<g fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><ellipse cx="8" cy="9.7" rx="3.5" ry="2.4"/><path d="M4.8 8.4C3.3 8.2 2.4 6.9 2.8 5.4c1.3-.2 2.5.7 3 2"/><path d="M11.2 8.4c1.5-.2 2.4-1.5 2-3-1.3-.2-2.5.7-3 2"/><path d="M6.7 12.1 5.7 14M9.3 12.1l1 1.9M5 10.2 3.7 11.1M11 10.2l1.3.9"/><circle cx="6.8" cy="7.8" r="0.6" fill="currentColor" stroke="none"/><circle cx="9.2" cy="7.8" r="0.6" fill="currentColor" stroke="none"/></g>"#,
};
