//! The in-app component kit: one page to judge materials, states and density.
//!
//! This is a lab, not a product surface. It lives behind `--components` /
//! `CRAB_RUST_COMPONENTS=1` and the Settings row, so the shell material pass can
//! iterate against real Rune components instead of a mockup.

use super::*;
use rune::TextStyle;

/// The CrabScape mark, baked in from `output/imagegen/Crab.iconset` so the grab is
/// the logo's crab rather than a redrawn glyph.
pub(super) const GRAB_PNG: &[u8] = include_bytes!("../assets/crab-mark.png");

/// The grab at `size` points. Falls back to the line glyph on the first frames, before
/// the image decode wakes the app.
pub(super) fn grab(state: &State, size: f32) -> El {
    match state.grab.as_ref().filter(|image| image.is_ready()) {
        Some(image) => el().w(size).h(size).pixels(image.pixels()),
        None => rune::icon(&icons::CRAB, size * 0.8).color(harbour::palette().brand),
    }
}

#[derive(Default)]
pub(super) struct ComponentsState {
    pub open: bool,
    pub field: TextEdit,
    pub search: TextEdit,
    pub note: TextEdit,
    pub composer: TextEdit,
}

pub(super) fn open(state: &mut State) {
    settings::close(state);
    library::dismiss(state);
    state.components.open = true;
}

pub(super) fn close(state: &mut State) {
    state.components.open = false;
}

/// Park the native CEF page while a full-window Rune surface covers it.
///
/// The page is a real child view, so leaving it in place paints a stale
/// rectangle over the lab. The lab never lays out the page slot, so the view
/// would otherwise keep the launch-time default rect. Parking is idempotent and
/// cheap; the page slot's `on_layout` restores the real rect on the next frame
/// after the lab closes.
pub(super) fn park_native_page(state: &State) {
    let mut slot = state.engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return;
    };
    let parked = Rect {
        x: -4_000.0,
        y: -4_000.0,
        width: 1.0,
        height: 1.0,
    };
    for id in state.browsers.values() {
        let _ = runtime.resize(*id, parked);
    }
}

fn color(hex: &str) -> rune::Color {
    rune::color::hex(hex).expect("valid component color")
}

fn label(text_value: &str) -> El {
    let p = harbour::palette();
    text(text_value.to_owned())
        .font(type_::LABEL)
        .color(p.secondary)
}

fn section(title: &str, description: &str, children: Vec<El>) -> El {
    let p = harbour::palette();
    let body = col()
        .w_full()
        .gap(12.0)
        .child(
            col()
                .w_full()
                .gap(3.0)
                .child(
                    text(title.to_owned())
                        .font(TextStyle::new(15.0, 650.0))
                        .color(p.text),
                )
                .child(text(description.to_owned()).color(p.secondary).wrap()),
        )
        .children(children);
    el().w_full()
        .padding(20.0)
        .radius(18.0)
        .backdrop_blur(14.0)
        .gradient(color("#ffffff").alpha(0.055), color("#ffffff").alpha(0.012))
        .border_gradient(
            1.0,
            color("#ffffff").alpha(0.24),
            color("#ffffff").alpha(0.03),
        )
        .shadow(16.0, 28.0, color("#05060a").alpha(0.18))
        .child(body)
}

fn swatch(name: &str, hex: &str) -> El {
    let p = harbour::palette();
    col()
        .gap(5.0)
        .child(
            el().w(46.0)
                .h(46.0)
                .radius(13.0)
                .fill(color(hex))
                .border(1.0, color("#ffffff").alpha(0.18))
                .shadow(5.0, 10.0, color("#000000").alpha(0.25)),
        )
        .child(text(name.to_owned()).font(type_::LABEL).color(p.secondary))
}

fn mark_tile(icon: &'static rune::Icon, size: f32, glyph: f32, tint: rune::Color) -> El {
    el().w(size)
        .h(size)
        .radius(size * 0.30)
        .center()
        .gradient(tint, tint.alpha(0.72))
        .border(1.0, color("#ffffff").alpha(0.24))
        .shadow(size * 0.10, size * 0.24, tint.alpha(0.30))
        .child(rune::icon(icon, glyph).color(rune::Color::WHITE))
}

fn marks(state: &State) -> El {
    let p = harbour::palette();
    let lockup = row()
        .w_full()
        .gap(14.0)
        .center_y()
        .child(grab(state, 56.0))
        .child(
            col()
                .w(0.0)
                .grow(1.0)
                .gap(2.0)
                .child(
                    text("CrabScape".to_owned())
                        .font(TextStyle::new(24.0, 700.0))
                        .color(p.text),
                )
                .child(
                    text(
                        "The grab is the logo's crab below the window controls; it is a mark, never an action."
                            .to_owned(),
                    )
                    .color(p.secondary)
                    .wrap(),
                ),
        );
    let mark_sizes = row().gap(16.0).center_y().child(label("Grab")).children(
        [16.0, 20.0, 28.0].into_iter().map(|size| {
            col()
                .gap(4.0)
                .center()
                .child(grab(state, size))
                .child(label(&format!("{size:.0}")))
        }),
    );
    let claw_sizes = row()
        .gap(16.0)
        .center_y()
        .child(label("Snip claw"))
        .children([12.0, 14.0, 16.0].into_iter().map(|size| {
            col()
                .gap(4.0)
                .center()
                .child(rune::icon(&icons::CLAW, size).color(p.text))
                .child(label(&format!("{size:.0}")))
        }));
    let sizes = row()
        .w_full()
        .gap(24.0)
        .center_y()
        .child(mark_sizes)
        .child(el().w(0.0).grow(1.0))
        .child(claw_sizes);
    let material = row()
        .w_full()
        .gap(12.0)
        .center_y()
        .child(grab(state, 40.0))
        .child(grab(state, 28.0))
        .child(mark_tile(&icons::CLAW, 40.0, 26.0, p.brand))
        .child(mark_tile(&icons::CLAW, 30.0, 20.0, color("#5b8def")))
        .child(el().w(0.0).grow(1.0))
        .child(
            ui::Button::new("Snip")
                .icon(&icons::CLAW)
                .variant(ui::ButtonVariant::Ghost)
                .size(ui::ButtonSize::Sm)
                .build()
                .key("kit-mark-snip"),
        );
    section(
        "Mark",
        "The grab is the app icon's crab. The claw is the Snip tool: a pincer, not scissors. The grab only ever gains a tile when something needs a launcher-sized badge.",
        vec![lockup, sizes, material],
    )
}

fn foundations() -> El {
    let p = harbour::palette();
    let swatches = row().w_full().gap(18.0).children([
        swatch("Coral", "#e15b45"),
        swatch("Peach", "#f2a65a"),
        swatch("Mint", "#5fd0a5"),
        swatch("Blueberry", "#5b8def"),
        swatch("Ink", "#17191e"),
        swatch("Paper", "#e8eaef"),
    ]);
    let type_scale = row()
        .w_full()
        .gap(28.0)
        .child(
            col()
                .gap(2.0)
                .child(
                    text("Display 24 / 700".to_owned())
                        .font(TextStyle::new(24.0, 700.0))
                        .color(p.text),
                )
                .child(label("Hero and kit page title")),
        )
        .child(
            col()
                .gap(2.0)
                .child(
                    text("Title 15 / 650".to_owned())
                        .font(TextStyle::new(15.0, 650.0))
                        .color(p.text),
                )
                .child(label("Section titles")),
        )
        .child(
            col()
                .gap(2.0)
                .child(
                    text("Body 13 / 400".to_owned())
                        .font(type_::BODY)
                        .color(p.text),
                )
                .child(label("Body and labels")),
        );
    let materials = row()
        .w_full()
        .gap(12.0)
        .child(
            col()
                .w(0.0)
                .grow(1.0)
                .h(82.0)
                .padding(12.0)
                .gap(4.0)
                .radius(14.0)
                .backdrop_blur(18.0)
                .fill(color("#1b1d22").alpha(0.52))
                .border(1.0, color("#ffffff").alpha(0.16))
                .child(
                    text("Thin glass".to_owned())
                        .font(type_::LABEL)
                        .color(p.text),
                )
                .child(text("blur 18 · alpha 0.52".to_owned()).color(p.secondary)),
        )
        .child(
            col()
                .w(0.0)
                .grow(1.0)
                .h(82.0)
                .padding(12.0)
                .gap(4.0)
                .radius(14.0)
                .backdrop_blur(12.0)
                .fill(color("#5b8def").alpha(0.20))
                .border(1.0, color("#ffffff").alpha(0.14))
                .child(
                    text("Blueberry wash".to_owned())
                        .font(type_::LABEL)
                        .color(p.text),
                )
                .child(text("accent tint · 0.20".to_owned()).color(p.secondary)),
        )
        .child(
            col()
                .w(0.0)
                .grow(1.0)
                .h(82.0)
                .padding(12.0)
                .gap(4.0)
                .radius(14.0)
                .backdrop_blur(12.0)
                .fill(color("#5fd0a5").alpha(0.18))
                .border(1.0, color("#ffffff").alpha(0.14))
                .child(
                    text("Mint wash".to_owned())
                        .font(type_::LABEL)
                        .color(p.text),
                )
                .child(text("success tint · 0.18".to_owned()).color(p.secondary)),
        );
    section(
        "Foundations",
        "Tokens for the glass pass: candy accents, quiet type and thin tinted translucency. Page content stays opaque; these materials are chrome only.",
        vec![swatches, type_scale, materials],
    )
}

fn buttons() -> El {
    let variants = row().w_full().gap(8.0).children([
        ui::Button::new("Primary").build().key("kit-btn-primary"),
        ui::Button::new("Outline")
            .variant(ui::ButtonVariant::Outline)
            .build()
            .key("kit-btn-outline"),
        ui::Button::new("Secondary")
            .variant(ui::ButtonVariant::Secondary)
            .build()
            .key("kit-btn-secondary"),
        ui::Button::new("Ghost")
            .variant(ui::ButtonVariant::Ghost)
            .build()
            .key("kit-btn-ghost"),
        ui::Button::new("Destructive")
            .variant(ui::ButtonVariant::Destructive)
            .build()
            .key("kit-btn-danger"),
    ]);
    let sizes = row().w_full().gap(8.0).center_y().children([
        ui::Button::new("Xs")
            .size(ui::ButtonSize::Xs)
            .build()
            .key("kit-btn-xs"),
        ui::Button::new("Sm")
            .size(ui::ButtonSize::Sm)
            .build()
            .key("kit-btn-sm"),
        ui::Button::new("Default").build().key("kit-btn-default"),
        ui::Button::new("Lg")
            .size(ui::ButtonSize::Lg)
            .build()
            .key("kit-btn-lg"),
        ui::Button::new("Touch")
            .size(ui::ButtonSize::Touch)
            .build()
            .key("kit-btn-touch"),
    ]);
    let glassy = row().w_full().gap(8.0).children([
        ui::Button::new("Glass primary")
            .build()
            .key("kit-btn-glass-primary")
            .fill(color("#5b8def").alpha(0.72))
            .border(1.0, color("#ffffff").alpha(0.30)),
        ui::Button::new("Glass quiet")
            .variant(ui::ButtonVariant::Secondary)
            .build()
            .key("kit-btn-glass-quiet")
            .fill(color("#ffffff").alpha(0.08))
            .border(1.0, color("#ffffff").alpha(0.18)),
        ui::Button::new("Glass danger")
            .variant(ui::ButtonVariant::Destructive)
            .build()
            .key("kit-btn-glass-danger")
            .fill(color("#ff6f61").alpha(0.16))
            .border(1.0, color("#ff6f61").alpha(0.45)),
    ]);
    let candy = row()
        .w_full()
        .gap(8.0)
        .center_y()
        .child(
            ui::Button::new("Candy")
                .build()
                .key("kit-btn-candy")
                .gradient(color("#e15b45"), color("#f08a5d"))
                .border(1.0, color("#ffffff").alpha(0.28))
                .shadow(3.0, 9.0, color("#e15b45").alpha(0.30)),
        )
        .child(
            ui::Button::new("Snip")
                .icon(&icons::CLAW)
                .variant(ui::ButtonVariant::Ghost)
                .size(ui::ButtonSize::Sm)
                .build()
                .key("kit-btn-snip"),
        )
        .child(el().w(0.0).grow(1.0))
        .child(
            ui::Button::new("Disabled")
                .enabled(false)
                .build()
                .key("kit-btn-disabled"),
        )
        .child(
            ui::Button::new("Pending")
                .pending(true)
                .build()
                .key("kit-btn-pending"),
        );
    section(
        "Buttons",
        "One outline, a soft tint, and a short rubbery settle. Hover lifts; focus is stronger than hover.",
        vec![variants, sizes, glassy, candy],
    )
}

fn inputs(state: &State) -> El {
    let fields = row()
        .w_full()
        .gap(12.0)
        .child(
            ui::field(&state.components.field, "Field", "Type here")
                .on_edit(|state: &mut State| &mut state.components.field)
                .w(260.0)
                .key("kit-field"),
        )
        .child(
            ui::search_field(&state.components.search, "Search", "Search components")
                .on_edit(|state: &mut State| &mut state.components.search)
                .w(260.0)
                .key("kit-search"),
        );
    let note = rune_kit::TextArea::new(&state.components.note)
        .label("Note")
        .width(Some(400.0))
        .placeholder("Write a note…")
        .rows(3)
        .max_height(120.0)
        .on_edit(|state: &mut State| &mut state.components.note)
        .build(harbour::kit())
        .key("kit-note");
    section(
        "Inputs",
        "Fields keep the compact 30–34 pt rhythm. Glass sits behind the field, not on the text.",
        vec![fields, note],
    )
}

fn selection() -> El {
    let p = harbour::palette();
    let tabs = ui::tabs(&["Page", "History", "Downloads"], 0, Some(300.0)).build(harbour::kit());
    let badges = row().w_full().gap(6.0).children([
        ui::StatusBadge::new("Ready")
            .tone(ui::StatusTone::Ok)
            .build(),
        ui::StatusBadge::new("Running")
            .tone(ui::StatusTone::Action)
            .build(),
        ui::StatusBadge::new("Needs you")
            .tone(ui::StatusTone::Warn)
            .build(),
        ui::StatusBadge::new("Failed")
            .tone(ui::StatusTone::Danger)
            .build(),
        ui::StatusBadge::new("Accent")
            .tone(ui::StatusTone::Accent)
            .build(),
        ui::StatusBadge::new("Muted")
            .tone(ui::StatusTone::Muted)
            .build(),
    ]);
    let rail = row()
        .w_full()
        .gap(8.0)
        .child(
            ui::RailItem::new(&icons::DOC, "Page")
                .selected(true)
                .build()
                .key("kit-rail-page"),
        )
        .child(
            ui::RailItem::new(&icons::CLOCK, "History")
                .build()
                .key("kit-rail-history"),
        )
        .child(
            ui::RailItem::new(&icons::SETTINGS, "Settings")
                .build()
                .key("kit-rail-settings"),
        );
    let nav = col()
        .w(180.0)
        .gap(2.0)
        .child(
            ui::NavItem::new("General")
                .selected(true)
                .build()
                .key("kit-nav-general"),
        )
        .child(
            ui::NavItem::new("Appearance")
                .build()
                .key("kit-nav-appearance"),
        )
        .child(
            ui::NavItem::new("Unavailable")
                .enabled(false)
                .build()
                .key("kit-nav-disabled"),
        );
    let _ = p;
    section(
        "Selection and status",
        "Blue marks selection and primary action only. Status is a word first, colour second.",
        vec![tabs, badges, rail, nav],
    )
}

fn structure() -> El {
    let k = harbour::kit();
    let p = harbour::palette();
    let avatar = el()
        .w(18.0)
        .h(18.0)
        .radius(6.0)
        .center()
        .fill(p.blue)
        .child(text("C".to_owned()).color(rune::Color::WHITE));
    let rows = col()
        .w(230.0)
        .gap(1.0)
        .child(
            ui::SidebarRow::new("Selected tab")
                .avatar(avatar)
                .selected(true)
                .build(k)
                .key("kit-row-selected"),
        )
        .child(
            ui::SidebarRow::new("Quiet row")
                .icon(&icons::DOC)
                .detail("2m")
                .build(k)
                .key("kit-row-quiet"),
        )
        .child(
            ui::SidebarRow::new("Folder member")
                .depth(1)
                .detail("3")
                .build(k)
                .key("kit-row-folder"),
        );
    let toolbar = ui::Toolbar::new()
        .child(
            rune_kit::IconButton::new(&icons::CHEVRON_LEFT)
                .variant(rune_kit::IconButtonVariant::Ghost)
                .control_size(rune_kit::ControlSize::Regular)
                .label("Back")
                .build(k),
        )
        .child(
            rune_kit::IconButton::new(&icons::RELOAD)
                .variant(rune_kit::IconButtonVariant::Ghost)
                .control_size(rune_kit::ControlSize::Regular)
                .label("Reload")
                .build(k),
        )
        .build();
    let page_section = ui::PageSection::new()
        .title("Page section")
        .description("A titled group with a quiet description.")
        .variant(ui::SectionVariant::Card)
        .child(text("Section content".to_owned()).color(p.text))
        .build()
        .w(360.0);
    let empty = ui::Empty::new("Nothing here")
        .description("Empty states name the next action, not the absence.")
        .build()
        .w(280.0);
    section(
        "Structure",
        "Sidebar rows, toolbar, sections and empty states at the compact 42/154/296 rhythm.",
        vec![rows, toolbar, page_section, empty],
    )
}

fn agent(state: &State) -> El {
    let p = harbour::palette();
    let header = row()
        .w_full()
        .h(42.0)
        .padding(12.0)
        .gap(7.0)
        .center_y()
        .child(text("Codex".to_owned()).font(type_::TITLE).color(p.text))
        .child(el().w(6.0).h(6.0).radius(3.0).fill(color("#5fd0a5")))
        .child(text("Connected".to_owned()).color(p.secondary));
    let activity = col()
        .w(280.0)
        .gap(6.0)
        .child(
            row()
                .gap(8.0)
                .center_y()
                .child(text("12:04".to_owned()).color(p.secondary).w(34.0))
                .child(
                    ui::StatusBadge::new("allowed")
                        .tone(ui::StatusTone::Ok)
                        .build(),
                )
                .child(text("click".to_owned()).color(p.text)),
        )
        .child(
            row()
                .gap(8.0)
                .center_y()
                .child(text("12:04".to_owned()).color(p.secondary).w(34.0))
                .child(
                    ui::StatusBadge::new("denied")
                        .tone(ui::StatusTone::Warn)
                        .build(),
                )
                .child(text("navigate".to_owned()).color(p.text)),
        );
    let approval = col()
        .w(330.0)
        .padding(16.0)
        .gap(9.0)
        .radius(16.0)
        .backdrop_blur(18.0)
        .fill(p.sidebar.alpha(0.68))
        .border(1.0, color("#ffffff").alpha(0.16))
        .shadow(12.0, 24.0, color("#000000").alpha(0.28))
        .child(
            row()
                .gap(8.0)
                .center_y()
                .child(
                    ui::StatusBadge::new("Approval required")
                        .tone(ui::StatusTone::Warn)
                        .build(),
                )
                .child(el().w(0.0).grow(1.0))
                .child(text("act:page".to_owned()).color(p.secondary)),
        )
        .child(
            text("Click on the page".to_owned())
                .font(TextStyle::new(15.0, 650.0))
                .color(p.text),
        )
        .child(text("https://bank.example".to_owned()).color(p.text))
        .child(
            text("Every agent action here needs the person's approval.".to_owned())
                .color(p.secondary)
                .wrap(),
        )
        .child(
            row()
                .w_full()
                .gap(8.0)
                .child(
                    ui::Button::new("Deny")
                        .variant(ui::ButtonVariant::Ghost)
                        .size(ui::ButtonSize::Sm)
                        .build(),
                )
                .child(el().w(0.0).grow(1.0))
                .child(
                    ui::Button::new("Allow once")
                        .size(ui::ButtonSize::Sm)
                        .build(),
                ),
        );
    let composer = rune_kit::TextArea::new(&state.components.composer)
        .label("Message")
        .width(Some(330.0))
        .placeholder("Write a message…")
        .rows(3)
        .max_height(100.0)
        .on_edit(|state: &mut State| &mut state.components.composer)
        .build(harbour::kit())
        .key("kit-composer");
    section(
        "Agent surfaces",
        "The chat header, activity, approval sheet and composer share the same glass and the same quiet type.",
        vec![header, activity, approval, composer],
    )
}

pub(super) fn page(state: &State) -> El {
    let p = harbour::palette();
    let header = row()
        .w_full()
        .h(64.0)
        .px(28.0)
        .gap(10.0)
        .center_y()
        .backdrop_blur(20.0)
        .fill(p.rail.alpha(0.36))
        .border(1.0, color("#ffffff").alpha(0.10))
        .child(grab(state, 34.0))
        .child(
            col()
                .gap(1.0)
                .child(
                    text("CrabScape Components".to_owned())
                        .font(TextStyle::new(22.0, 700.0))
                        .color(p.text),
                )
                .child(
                    text("HAR-1 material lab · glassy / saccharine".to_owned()).color(p.secondary),
                ),
        )
        .child(el().w(0.0).grow(1.0))
        .child(
            ui::Button::new("Close")
                .variant(ui::ButtonVariant::Ghost)
                .size(ui::ButtonSize::Sm)
                .build()
                .key("kit-close")
                .on_press_tx(|state: &mut State, _tx| close(state)),
        );
    let backdrop = el()
        .absolute(0.0, 0.0)
        .w_full()
        .h_full()
        .gradient(color("#3a2a63"), color("#0f3b40"));
    let blobs = el()
        .absolute(0.0, 0.0)
        .w_full()
        .h_full()
        .child(
            el().absolute(40.0, 30.0)
                .size(560.0, 560.0)
                .radius(280.0)
                .fill(color("#ff6f61").alpha(0.52))
                .blur(70.0),
        )
        .child(
            el().absolute(300.0, 700.0)
                .size(420.0, 420.0)
                .radius(210.0)
                .fill(color("#f2a65a").alpha(0.46))
                .blur(74.0),
        )
        .child(
            el().absolute(430.0, 20.0)
                .size(480.0, 480.0)
                .radius(240.0)
                .fill(color("#5fd0a5").alpha(0.52))
                .blur(74.0),
        )
        .child(
            el().absolute(700.0, 330.0)
                .size(580.0, 580.0)
                .radius(290.0)
                .fill(color("#6b8cff").alpha(0.56))
                .blur(80.0),
        )
        .child(
            el().absolute(880.0, 60.0)
                .size(380.0, 380.0)
                .radius(190.0)
                .fill(color("#a06bff").alpha(0.44))
                .blur(70.0),
        )
        .child(
            el().absolute(120.0, 940.0)
                .size(620.0, 620.0)
                .radius(310.0)
                .fill(color("#3f8f8c").alpha(0.42))
                .blur(80.0),
        );
    let left = col()
        .w(0.0)
        .grow(1.0)
        .gap(18.0)
        .child(marks(state))
        .child(foundations())
        .child(inputs(state))
        .child(structure());
    let right = col()
        .w(0.0)
        .grow(1.0)
        .gap(18.0)
        .child(buttons())
        .child(selection())
        .child(agent(state));
    let content = col()
        .w_full()
        .h(0.0)
        .grow(1.0)
        .min_h(0.0)
        .scroll(rune::ScrollSpec {
            stick_bottom: false,
        })
        .padding(28.0)
        .child(
            row()
                .w_full()
                .gap(18.0)
                .items_start()
                .child(left)
                .child(right),
        );
    col()
        .key("rust-components")
        .w_full()
        .h_full()
        .fill(p.rail)
        .child(backdrop)
        .child(blobs)
        .child(header)
        .child(content)
}
