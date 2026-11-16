//! The app's icon set: lucide-style 16-unit glyphs drawn in `currentColor`.
//!
//! The CHS web kit uses lucide; these are the handful the desktop chrome needs, kept local so the
//! app has no runtime icon dependency.

use rune::Icon;

pub static CHEVRON_LEFT: Icon = Icon {
    name: "chevron-left",
    view: 16.0,
    body: r#"<path d="M10 3.5 5.5 8l4.5 4.5"/>"#,
};

pub static CHEVRON_RIGHT: Icon = Icon {
    name: "chevron-right",
    view: 16.0,
    body: r#"<path d="M6 3.5 10.5 8 6 12.5"/>"#,
};

pub static RELOAD: Icon = Icon {
    name: "reload",
    view: 16.0,
    body: r#"<path d="M13 8a5 5 0 1 1-1.6-3.7"/><path d="M13 2.6V5h-2.4"/>"#,
};

pub static STAR: Icon = Icon {
    name: "star",
    view: 16.0,
    body: r#"<path d="m8 2.4 1.7 3.6 3.9.6-2.8 2.8.7 3.9L8 11.5l-3.5 1.8.7-3.9-2.8-2.8 3.9-.6z"/>"#,
};

pub static PLUS: Icon = Icon {
    name: "plus",
    view: 16.0,
    body: r#"<path d="M8 3v10M3 8h10"/>"#,
};

pub static DOC: Icon = Icon {
    name: "doc",
    view: 16.0,
    body: r#"<path d="M4 2.5h5l3 3v8H4z"/><path d="M9 2.5v3h3"/>"#,
};

pub static CLOCK: Icon = Icon {
    name: "clock",
    view: 16.0,
    body: r#"<circle cx="8" cy="8" r="5.5"/><path d="M8 4.8V8l2.2 1.3"/>"#,
};

pub static DOWNLOAD: Icon = Icon {
    name: "download",
    view: 16.0,
    body: r#"<path d="M8 2.6v7"/><path d="m5 6.8 3 3 3-3"/><path d="M3 12.6h10"/>"#,
};

pub static BOOK: Icon = Icon {
    name: "book",
    view: 16.0,
    body: r#"<path d="M3 3h4a2 2 0 0 1 2 2v8a2 2 0 0 0-2-2H3z"/><path d="M13 3H9a2 2 0 0 0-2 2v8a2 2 0 0 1 2-2h4z"/>"#,
};

pub static CLOSE: Icon = Icon {
    name: "close",
    view: 16.0,
    body: r#"<path d="M4 4l8 8M12 4l-8 8"/>"#,
};

pub static SEND: Icon = Icon {
    name: "send",
    view: 16.0,
    body: r#"<path d="M8 13V3"/><path d="M4.5 6.5 8 3l3.5 3.5"/>"#,
};

pub static PANEL: Icon = Icon {
    name: "panel",
    view: 16.0,
    body: r#"<rect x="2.5" y="3" width="11" height="10" rx="2"/><path d="M10 3v10"/>"#,
};

pub static CLAW: Icon = Icon {
    name: "claw",
    view: 16.0,
    body: r#"<path d="M3.5 3.5c2.6 0 4.2 1.7 4.2 4.5s-1.6 4.5-4.2 4.5"/><path d="M12.5 3.5c-2.6 0-4.2 1.7-4.2 4.5s1.6 4.5 4.2 4.5"/>"#,
};

pub static MESSAGE: Icon = Icon {
    name: "message",
    view: 16.0,
    body: r#"<path d="M3 3.5h10v7H7l-4 3z"/>"#,
};
