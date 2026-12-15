//! Off-screen (windowless) rendering primitives for CEF.
//!
//! These types are plain data: they validate a windowless viewport, describe
//! the BGRA buffer CEF hands to `CefRenderHandler::OnPaint`, and hold one full
//! frame at a time. No CEF API is touched here, so the module is testable
//! without a live framework.
//!
//! The pinned CEF software OSR contract (`cef_render_handler.h`):
//!
//! - `GetViewRect` answers in view DIP coordinates and must be non-empty.
//! - `GetScreenInfo` reports the device scale factor used to scale paint.
//! - `OnPaint` receives `width * height * 4` bytes of BGRA with an upper-left
//!   origin. There is no row padding, so the stride is always `width * 4`.
//!
//! Input lives in the same space: `SendMouseClickEvent`, `SendMouseMoveEvent`
//! and `SendMouseWheelEvent` document `x`/`y` as view coordinates, and
//! `GetViewRect` documents that view rectangle in screen DIP. A view DIP is not
//! a device pixel, so OSR input must not be multiplied by the device scale that
//! sizes `OnPaint`.
//!
//! # IME text is UTF-16
//!
//! `ImeSetComposition`, `ImeCommitText` and `OnImeCompositionRangeChanged` all
//! speak UTF-16: the strings are `cef_string_t` (UTF-16 code units) and both
//! ranges count UTF-16 code units. That is not a byte offset and not a `char`
//! index — astral text is two code units per scalar, so `"😀"` is length 2 and
//! a selection of `(2, 2)` places the caret after it. [`OsrComposition`] and
//! [`utf16_offset`] keep that conversion in one place.

/// Bytes per pixel in CEF's software OSR paint buffer (BGRA).
pub const BYTES_PER_PIXEL: usize = 4;
/// Lowest accepted device scale factor.
pub const MIN_DEVICE_SCALE: f64 = 0.1;
/// Highest accepted device scale factor.
pub const MAX_DEVICE_SCALE: f64 = 4.0;

/// Logical size and device scale for one windowless browser.
///
/// Width and height are in view DIP (logical points), matching `GetViewRect`.
/// The device scale is applied when predicting the paint buffer size, because
/// `OnPaint` delivers device pixels.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct OsrViewport {
    pub width: i32,
    pub height: i32,
    pub device_scale: f64,
}

impl OsrViewport {
    /// Build a validated viewport.
    pub fn new(width: i32, height: i32, device_scale: f64) -> Result<Self, OsrError> {
        let viewport = Self {
            width,
            height,
            device_scale,
        };
        viewport.validate()?;
        Ok(viewport)
    }

    /// Reject a viewport that cannot describe a non-empty paint surface.
    pub fn validate(&self) -> Result<(), OsrError> {
        if self.width <= 0 {
            return Err(OsrError::NonPositiveWidth(self.width));
        }
        if self.height <= 0 {
            return Err(OsrError::NonPositiveHeight(self.height));
        }
        // `contains` is already false for NaN, but reject it explicitly so the
        // intent survives a later rewrite of this check.
        if !self.device_scale.is_finite()
            || !(MIN_DEVICE_SCALE..=MAX_DEVICE_SCALE).contains(&self.device_scale)
        {
            return Err(OsrError::InvalidDeviceScale(self.device_scale));
        }
        Ok(())
    }

    /// The rectangle `GetViewRect` reports: `(x, y, width, height)` in DIP.
    pub fn view_rect(&self) -> (i32, i32, i32, i32) {
        (0, 0, self.width, self.height)
    }

    /// Width of the paint buffer in device pixels.
    pub fn pixel_width(&self) -> Result<i32, OsrError> {
        self.validate()?;
        scaled_dimension(self.width, self.device_scale)
    }

    /// Height of the paint buffer in device pixels.
    pub fn pixel_height(&self) -> Result<i32, OsrError> {
        self.validate()?;
        scaled_dimension(self.height, self.device_scale)
    }
}

/// One mouse event in view DIP, the space `GetViewRect` answers and the CEF
/// mouse input methods take.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct OsrMouseEvent {
    pub x: i32,
    pub y: i32,
    /// `cef_event_flags_t_EVENTFLAG_*` bits; see [`modifiers`].
    pub modifiers: u32,
}

impl OsrMouseEvent {
    /// A point in the view, with no modifier bits.
    pub fn new(x: i32, y: i32) -> Self {
        Self {
            x,
            y,
            modifiers: modifiers::NONE,
        }
    }

    /// Add modifier and held-button bits.
    pub fn with_modifiers(mut self, modifiers: u32) -> Self {
        self.modifiers = modifiers;
        self
    }
}

/// One CSS-pixel coordinate or wheel delta as whole view DIP at page `zoom`.
///
/// A page script measures the top document in CSS pixels; CEF's windowless
/// mouse methods take view DIP. Page zoom is the ratio between them, so a
/// script point or a DOM wheel delta is multiplied by `zoom` before it reaches
/// `SendMouseMoveEvent`/`SendMouseWheelEvent`. A non-finite or non-positive zoom
/// falls back to 1:1 rather than sending a wrapped integer, and the result clamps
/// at the `i32` range like the pointer path does.
pub fn view_dip(value: f64, zoom: f64) -> i32 {
    let scale = if zoom.is_finite() && zoom > 0.0 {
        zoom
    } else {
        1.0
    };
    let scaled = (value * scale).round();
    if scaled.is_nan() {
        return 0;
    }
    if scaled <= i32::MIN as f64 {
        i32::MIN
    } else if scaled >= i32::MAX as f64 {
        i32::MAX
    } else {
        scaled as i32
    }
}

/// One DOM/CSS-pixel wheel delta as CEF's native windowless wheel delta.
///
/// The agent request uses the DOM sign: positive `deltaY` scrolls content down.
/// CEF's `SendMouseWheelEvent` keeps the platform sign instead,
/// where positive moves content up and left, so the signal is negated once
/// here alongside the zoom scaling.
pub fn wheel_delta(delta: f64, zoom: f64) -> i32 {
    view_dip(-delta, zoom)
}

/// Mouse buttons `SendMouseClickEvent` accepts.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum OsrMouseButton {
    #[default]
    Left,
    Middle,
    Right,
}

/// Which `cef_key_event_t` one keyboard input becomes.
///
/// A typed character is two events in CEF: a raw key down for the key and a
/// separate `Char` for its text. `CefKeyEvent` documents that `KEYEVENT_CHAR`
/// is what performs text input.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OsrKeyPhase {
    Down,
    Up,
    Char,
}

/// A keyboard input in the fields CEF's legacy `cef_key_event_t` takes.
///
/// `windows_key_code` is the Windows virtual-key code CEF and Blink use on
/// every platform (VK_*), and `character` is a single UTF-16 code unit. Text
/// outside the BMP needs IME and is out of OSR-3's scope; [`Self::character`]
/// rejects it rather than truncating a surrogate pair.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct OsrKeyEvent {
    pub windows_key_code: i32,
    pub native_key_code: i32,
    pub character: u16,
    /// `cef_event_flags_t_EVENTFLAG_*` bits; see [`modifiers`].
    pub modifiers: u32,
    pub is_system_key: bool,
    /// True when the page's focused element is an editable field, which lets
    /// CEF route shortcut-shaped keys to the renderer for editing.
    pub focus_on_editable_field: bool,
}

impl OsrKeyEvent {
    /// A key with no text, for raw key down and key up.
    pub fn new(windows_key_code: i32, modifiers: u32) -> Self {
        Self {
            windows_key_code,
            modifiers,
            ..Self::default()
        }
    }

    /// A character event for one BMP character.
    pub fn character(character: char, windows_key_code: i32, modifiers: u32) -> Option<Self> {
        let character = u16::try_from(u32::from(character)).ok()?;
        Some(Self {
            windows_key_code,
            character,
            modifiers,
            ..Self::default()
        })
    }

    /// True when the event carries neither a key code nor a character.
    pub fn is_empty(&self) -> bool {
        self.windows_key_code == 0 && self.character == 0
    }
}

/// Longest composition accepted by [`OsrComposition`], in UTF-16 code units.
pub const MAX_COMPOSITION_UNITS: usize = 4096;
/// Longest text one `ImeCommitText` accepts, in UTF-16 code units.
///
/// A commit is text insertion, not marked composition, so it is not bounded by
/// the composition limit. The windowed fill contract is 32 KiB of UTF-8, which
/// cannot contain more than 32,768 UTF-16 units for BMP text.
pub const MAX_COMMIT_UNITS: usize = 32_768;
/// Most character bounds retained from one `OnImeCompositionRangeChanged`.
pub const MAX_IME_BOUNDS: usize = 4096;

/// One IME composition in the units CEF's `ImeSetComposition` takes.
///
/// `text` is a Rust `String` but every offset here is a UTF-16 code unit,
/// matching `cef_string_t` and `cef_range_t`. The selection defaults to a caret
/// at the end of the text.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OsrComposition {
    pub text: String,
    /// Selection inside `text`, as `(from, to)` UTF-16 code units.
    pub selection: (u32, u32),
}

impl OsrComposition {
    /// A composition with the caret after its last code unit.
    pub fn new(text: impl Into<String>) -> Self {
        let text = text.into();
        let caret = utf16_units(&text);
        Self {
            text,
            selection: (caret, caret),
        }
    }

    /// A composition with an explicit UTF-16 selection.
    pub fn with_selection(text: impl Into<String>, from: u32, to: u32) -> Self {
        Self {
            text: text.into(),
            selection: (from, to),
        }
    }

    /// Length of the composition in UTF-16 code units.
    pub fn utf16_len(&self) -> u32 {
        utf16_units(&self.text)
    }

    /// Reject a composition CEF cannot take.
    ///
    /// A selection outside the text, or one that ends before it starts, would
    /// make Blink place a caret in the middle of a surrogate pair or ignore the
    /// composition; both are refused here instead of being clamped silently.
    pub fn validate(&self) -> Result<(), OsrError> {
        let units = self.utf16_len();
        let units_usize = usize::try_from(units).unwrap_or(usize::MAX);
        if units_usize > MAX_COMPOSITION_UNITS {
            return Err(OsrError::ImeCompositionTooLong(units_usize));
        }
        let (from, to) = self.selection;
        if from > to || to > units {
            return Err(OsrError::InvalidImeSelection { units, from, to });
        }
        Ok(())
    }
}

/// One character's bounds reported by `OnImeCompositionRangeChanged`, in view DIP.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct OsrRect {
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
}

impl OsrRect {
    pub fn new(x: i32, y: i32, width: i32, height: i32) -> Self {
        Self {
            x,
            y,
            width,
            height,
        }
    }

    /// True when the rect carries no area.
    pub fn is_empty(&self) -> bool {
        self.width <= 0 || self.height <= 0
    }

    /// The smallest rect covering both.
    pub fn union(self, other: Self) -> Self {
        let left = self.x.min(other.x);
        let top = self.y.min(other.y);
        let right = (self.x + self.width).max(other.x + other.width);
        let bottom = (self.y + self.height).max(other.y + other.height);
        Self::new(left, top, right - left, bottom - top)
    }
}

/// The newest composition range CEF reported for one browser.
///
/// `selected` and the index into `character_bounds` are UTF-16 code units
/// relative to the composition text, so character `n` of a composition whose
/// first scalar is astral starts at unit 2. Latest report wins: a newer range
/// replaces an older one wholesale rather than being merged.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct OsrImeRange {
    /// The selected range inside the composition, as `(from, to)`.
    pub selected: (u32, u32),
    /// One rect per composition character, in view DIP.
    pub character_bounds: Vec<OsrRect>,
}

impl OsrImeRange {
    /// Build a range, normalising the selection order and bounding its size.
    pub fn new(selected: (u32, u32), mut character_bounds: Vec<OsrRect>) -> Self {
        character_bounds.truncate(MAX_IME_BOUNDS);
        let (from, to) = selected;
        Self {
            selected: if from <= to { (from, to) } else { (to, from) },
            character_bounds,
        }
    }

    /// The rect a candidate window should sit above, in view DIP.
    ///
    /// The union of the selected characters; for an empty selection, the
    /// character the caret is on (or the last one past the end). `None` when
    /// CEF has not reported any usable bounds yet.
    pub fn caret_rect(&self) -> Option<OsrRect> {
        let count = self.character_bounds.len();
        if count == 0 {
            return None;
        }
        let (from, to) = self.selected;
        let from = usize::try_from(from).unwrap_or(usize::MAX).min(count);
        let to = usize::try_from(to).unwrap_or(usize::MAX).min(count);
        let rect = if from < to {
            self.character_bounds[from..to]
                .iter()
                .copied()
                .reduce(OsrRect::union)
        } else {
            self.character_bounds
                .get(from)
                .or_else(|| self.character_bounds.last())
                .copied()
        };
        rect.filter(|rect| !rect.is_empty()).or_else(|| {
            self.character_bounds
                .iter()
                .rev()
                .copied()
                .find(|rect| !rect.is_empty())
        })
    }
}

/// The length of `text` in UTF-16 code units.
///
/// This is the unit `cef_string_t` and `cef_range_t` both use. A scalar above
/// the BMP is two units.
pub fn utf16_units(text: &str) -> u32 {
    u32::try_from(text.encode_utf16().count()).unwrap_or(u32::MAX)
}

/// A byte offset in `text` as a UTF-16 code-unit offset.
///
/// Byte offsets from an editor are clamped to the string and rounded down to a
/// char boundary, so the result never splits a surrogate pair: an offset inside
/// an astral scalar maps to the unit before it.
pub fn utf16_offset(text: &str, byte: usize) -> u32 {
    let mut byte = byte.min(text.len());
    while !text.is_char_boundary(byte) {
        byte -= 1;
    }
    utf16_units(&text[..byte])
}

/// CEF event-flag bits, shared by mouse and key events.
///
/// The values are the pinned CEF 150 generated constants, so callers in other
/// crates do not need the private bindings module.
pub mod modifiers {
    use crate::cef150;

    pub const NONE: u32 = 0;
    pub const SHIFT: u32 = cef150::cef_event_flags_t_EVENTFLAG_SHIFT_DOWN;
    pub const CONTROL: u32 = cef150::cef_event_flags_t_EVENTFLAG_CONTROL_DOWN;
    pub const ALT: u32 = cef150::cef_event_flags_t_EVENTFLAG_ALT_DOWN;
    pub const LEFT_BUTTON: u32 = cef150::cef_event_flags_t_EVENTFLAG_LEFT_MOUSE_BUTTON;
    pub const MIDDLE_BUTTON: u32 = cef150::cef_event_flags_t_EVENTFLAG_MIDDLE_MOUSE_BUTTON;
    pub const RIGHT_BUTTON: u32 = cef150::cef_event_flags_t_EVENTFLAG_RIGHT_MOUSE_BUTTON;
    pub const COMMAND: u32 = cef150::cef_event_flags_t_EVENTFLAG_COMMAND_DOWN;
}

/// One full BGRA frame received from `OnPaint`.
///
/// Frames are always tightly packed (`stride == width * 4`, upper-left
/// origin). Construction validates both the stride and the buffer length so a
/// partially written or padded buffer cannot be mistaken for a frame.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct OsrFrame {
    pub width: i32,
    pub height: i32,
    pub stride: usize,
    pub bgra: Vec<u8>,
}

impl OsrFrame {
    /// Wrap an existing buffer after validating its layout.
    pub fn new(width: i32, height: i32, stride: usize, bgra: Vec<u8>) -> Result<Self, OsrError> {
        let (expected_stride, expected_len) = frame_layout(width, height)?;
        if stride != expected_stride {
            return Err(OsrError::InvalidStride {
                expected: expected_stride,
                actual: stride,
            });
        }
        if bgra.len() != expected_len {
            return Err(OsrError::InvalidByteLength {
                expected: expected_len,
                actual: bgra.len(),
            });
        }
        Ok(Self {
            width,
            height,
            stride,
            bgra,
        })
    }

    /// Allocate a zeroed frame for the given device-pixel size.
    pub fn allocate(width: i32, height: i32) -> Result<Self, OsrError> {
        let (stride, byte_len) = frame_layout(width, height)?;
        Ok(Self {
            width,
            height,
            stride,
            bgra: vec![0; byte_len],
        })
    }

    /// Allocate a frame and copy `src` into it.
    pub fn from_bgra(width: i32, height: i32, src: &[u8]) -> Result<Self, OsrError> {
        let mut frame = Self::allocate(width, height)?;
        frame.copy_from_bgra(src)?;
        Ok(frame)
    }

    /// Replace this frame's pixels with `src`.
    ///
    /// The source must be exactly one tightly packed frame. A wrong-length
    /// source is rejected instead of being clipped, because a partial copy
    /// would leave stale pixels from the previous frame.
    pub fn copy_from_bgra(&mut self, src: &[u8]) -> Result<(), OsrError> {
        let expected = self.bgra.len();
        if src.len() != expected {
            return Err(OsrError::InvalidByteLength {
                expected,
                actual: src.len(),
            });
        }
        self.bgra.copy_from_slice(src);
        Ok(())
    }

    /// True when the frame already has the given device-pixel size.
    pub fn has_size(&self, width: i32, height: i32) -> bool {
        self.width == width && self.height == height
    }

    /// Number of pixel bytes in this frame.
    pub fn byte_len(&self) -> usize {
        self.bgra.len()
    }

    /// Copy `src` over this frame with its upper-left at `(x, y)`, clipping.
    ///
    /// Both frames are tightly packed BGRA. The popup a windowless browser
    /// paints is a separate buffer anchored inside the view, so composition is
    /// this one blit; coordinates outside either frame are simply skipped.
    pub fn overlay(&mut self, src: &OsrFrame, x: i32, y: i32) {
        let left = i64::from(x).max(0);
        let top = i64::from(y).max(0);
        let right = (i64::from(x) + i64::from(src.width)).min(i64::from(self.width));
        let bottom = (i64::from(y) + i64::from(src.height)).min(i64::from(self.height));
        if right <= left || bottom <= top {
            return;
        }
        let copy = (right - left) as usize * BYTES_PER_PIXEL;
        for row in top..bottom {
            let dst = row as usize * self.stride + left as usize * BYTES_PER_PIXEL;
            let src_row = (row - i64::from(y)) as usize;
            let src_col = (left - i64::from(x)) as usize;
            let src_offset = src_row * src.stride + src_col * BYTES_PER_PIXEL;
            self.bgra[dst..dst + copy].copy_from_slice(&src.bgra[src_offset..src_offset + copy]);
        }
    }
}

/// Expected paint buffer size, in bytes, for one viewport.
///
/// This is a preflight: CEF reports the authoritative `width` and `height` in
/// `OnPaint`, which can lag a resize. Both are device pixels.
pub fn frame_size(viewport: OsrViewport) -> Result<usize, OsrError> {
    frame_bytes(viewport.pixel_width()?, viewport.pixel_height()?)
}

/// Create a validated viewport only to size a buffer from CEF's own dimensions.
pub(crate) fn frame_bytes(width: i32, height: i32) -> Result<usize, OsrError> {
    frame_layout(width, height).map(|(_, byte_len)| byte_len)
}

/// `(stride, byte_len)` for a tightly packed BGRA frame.
fn frame_layout(width: i32, height: i32) -> Result<(usize, usize), OsrError> {
    if width <= 0 {
        return Err(OsrError::NonPositiveWidth(width));
    }
    if height <= 0 {
        return Err(OsrError::NonPositiveHeight(height));
    }
    let stride = (width as usize)
        .checked_mul(BYTES_PER_PIXEL)
        .ok_or(OsrError::DimensionOverflow)?;
    let byte_len = stride
        .checked_mul(height as usize)
        .ok_or(OsrError::DimensionOverflow)?;
    Ok((stride, byte_len))
}

/// Convert a DIP dimension to device pixels, never below one pixel.
fn scaled_dimension(dip: i32, scale: f64) -> Result<i32, OsrError> {
    let pixels = ((dip as f64) * scale).round().max(1.0);
    if pixels > i32::MAX as f64 {
        return Err(OsrError::DimensionOverflow);
    }
    Ok(pixels as i32)
}

/// Viewport or frame layout failures.
#[derive(Clone, Debug, PartialEq)]
pub enum OsrError {
    NonPositiveWidth(i32),
    NonPositiveHeight(i32),
    InvalidDeviceScale(f64),
    InvalidStride {
        expected: usize,
        actual: usize,
    },
    InvalidByteLength {
        expected: usize,
        actual: usize,
    },
    DimensionOverflow,
    /// Composition selection outside its text, or ordered backwards.
    InvalidImeSelection {
        units: u32,
        from: u32,
        to: u32,
    },
    /// Composition text longer than [`MAX_COMPOSITION_UNITS`].
    ImeCompositionTooLong(usize),
}

impl std::fmt::Display for OsrError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NonPositiveWidth(width) => {
                write!(f, "off-screen viewport width must be positive, got {width}")
            }
            Self::NonPositiveHeight(height) => {
                write!(f, "off-screen viewport height must be positive, got {height}")
            }
            Self::InvalidDeviceScale(scale) => write!(
                f,
                "off-screen device scale must be finite and between {MIN_DEVICE_SCALE} and {MAX_DEVICE_SCALE}, got {scale}"
            ),
            Self::InvalidStride { expected, actual } => write!(
                f,
                "off-screen frame stride must be {expected} bytes, got {actual}"
            ),
            Self::InvalidByteLength { expected, actual } => write!(
                f,
                "off-screen frame must be {expected} bytes, got {actual}"
            ),
            Self::DimensionOverflow => {
                f.write_str("off-screen frame dimensions exceed the supported byte size")
            }
            Self::InvalidImeSelection { units, from, to } => write!(
                f,
                "IME composition selection {from}..{to} is outside the {units} UTF-16 code units of the text"
            ),
            Self::ImeCompositionTooLong(units) => write!(
                f,
                "IME composition is {units} UTF-16 code units, above the {MAX_COMPOSITION_UNITS} unit limit"
            ),
        }
    }
}

impl std::error::Error for OsrError {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn css_points_and_wheel_deltas_scale_to_view_dip() {
        assert_eq!(view_dip(10.2, 1.0), 10);
        assert_eq!(view_dip(10.6, 1.0), 11);
        assert_eq!(view_dip(10.0, 2.0), 20);
        assert_eq!(view_dip(-120.0, 1.0), -120);
        // A vanished zoom falls back to 1:1 instead of erasing the input.
        for zoom in [0.0, -1.0, f64::NAN, f64::INFINITY] {
            assert_eq!(view_dip(12.0, zoom), 12, "zoom {zoom}");
        }
        assert_eq!(view_dip(f64::NAN, 1.0), 0);
        assert_eq!(view_dip(f64::INFINITY, 1.0), i32::MAX);
        assert_eq!(view_dip(f64::NEG_INFINITY, 1.0), i32::MIN);

        // The DOM sign is positive-down; CEF's native wheel is positive-up.
        assert_eq!(wheel_delta(700.0, 1.0), -700);
        assert_eq!(wheel_delta(-120.0, 1.0), 120);
        assert_eq!(wheel_delta(100.0, 2.0), -200);
        assert_eq!(wheel_delta(-120.0, f64::NAN), 120);
    }

    #[test]
    fn accepts_a_representative_viewport_and_reports_its_view_rect() {
        let viewport = OsrViewport::new(1280, 800, 2.0).unwrap();
        assert_eq!(viewport.view_rect(), (0, 0, 1280, 800));
        assert_eq!(viewport.validate(), Ok(()));
        assert_eq!(viewport.pixel_width(), Ok(2560));
        assert_eq!(viewport.pixel_height(), Ok(1600));
    }

    #[test]
    fn rejects_non_positive_dimensions() {
        assert_eq!(
            OsrViewport::new(0, 800, 1.0),
            Err(OsrError::NonPositiveWidth(0))
        );
        assert_eq!(
            OsrViewport::new(-4, 800, 1.0),
            Err(OsrError::NonPositiveWidth(-4))
        );
        assert_eq!(
            OsrViewport::new(1280, 0, 1.0),
            Err(OsrError::NonPositiveHeight(0))
        );
        assert_eq!(
            OsrViewport::new(1280, -1, 1.0),
            Err(OsrError::NonPositiveHeight(-1))
        );
    }

    #[test]
    fn rejects_device_scales_outside_the_supported_range() {
        for scale in [0.0, -1.0, 0.09, 4.01, f64::INFINITY, f64::NEG_INFINITY] {
            assert_eq!(
                OsrViewport::new(1280, 800, scale),
                Err(OsrError::InvalidDeviceScale(scale)),
                "scale {scale} should be rejected"
            );
        }
        // NaN never compares equal to itself, so match it structurally.
        assert!(matches!(
            OsrViewport::new(1280, 800, f64::NAN),
            Err(OsrError::InvalidDeviceScale(scale)) if scale.is_nan()
        ));
        for scale in [MIN_DEVICE_SCALE, 1.0, 1.5, 2.0, MAX_DEVICE_SCALE] {
            assert_eq!(
                OsrViewport::new(1280, 800, scale).map(|v| v.device_scale),
                Ok(scale)
            );
        }
    }

    #[test]
    fn frame_size_tracks_device_scale() {
        assert_eq!(
            frame_size(OsrViewport::new(800, 600, 1.0).unwrap()),
            Ok(1_920_000)
        );
        assert_eq!(
            frame_size(OsrViewport::new(800, 600, 2.0).unwrap()),
            Ok(7_680_000)
        );
        assert_eq!(frame_size(OsrViewport::new(1, 1, 0.1).unwrap()), Ok(4));
        assert_eq!(
            frame_size(OsrViewport {
                width: 0,
                height: 600,
                device_scale: 1.0,
            }),
            Err(OsrError::NonPositiveWidth(0))
        );
    }

    #[test]
    fn rejects_device_pixel_sizes_that_cannot_be_represented() {
        // 2^31-1 DIP at 4x is far beyond a positive i32 pixel width.
        let viewport = OsrViewport {
            width: i32::MAX,
            height: 1,
            device_scale: MAX_DEVICE_SCALE,
        };
        assert_eq!(frame_size(viewport), Err(OsrError::DimensionOverflow));
    }

    #[test]
    fn frame_constructor_rejects_a_stride_that_is_not_width_times_four() {
        let bytes = vec![0; 8 * 4 * 4];
        for stride in [0, 8 * 4 - 1, 8 * 4 + 4] {
            assert_eq!(
                OsrFrame::new(8, 4, stride, bytes.clone()),
                Err(OsrError::InvalidStride {
                    expected: 8 * 4,
                    actual: stride,
                })
            );
        }
        let frame = OsrFrame::new(8, 4, 8 * 4, bytes).unwrap();
        assert_eq!(frame.stride, 8 * 4);
        assert_eq!(frame.byte_len(), 8 * 4 * 4);
    }

    #[test]
    fn frame_constructor_rejects_a_buffer_of_the_wrong_length() {
        for len in [0, 8 * 4 * 4 - 1, 8 * 4 * 4 + 1] {
            assert_eq!(
                OsrFrame::new(8, 4, 8 * 4, vec![0; len]),
                Err(OsrError::InvalidByteLength {
                    expected: 8 * 4 * 4,
                    actual: len,
                })
            );
        }
    }

    #[test]
    fn frame_constructor_rejects_non_positive_dimensions() {
        assert_eq!(
            OsrFrame::new(0, 4, 0, Vec::new()),
            Err(OsrError::NonPositiveWidth(0))
        );
        assert_eq!(
            OsrFrame::new(8, 0, 8 * 4, Vec::new()),
            Err(OsrError::NonPositiveHeight(0))
        );
        assert_eq!(
            OsrFrame::allocate(-1, 4),
            Err(OsrError::NonPositiveWidth(-1))
        );
    }

    #[test]
    fn allocated_frames_are_zeroed_and_tightly_packed() {
        let frame = OsrFrame::allocate(640, 480).unwrap();
        assert_eq!(frame.width, 640);
        assert_eq!(frame.height, 480);
        assert_eq!(frame.stride, 640 * 4);
        assert_eq!(frame.byte_len(), 640 * 4 * 480);
        assert!(frame.bgra.iter().all(|byte| *byte == 0));
        assert!(frame.has_size(640, 480));
        assert!(!frame.has_size(641, 480));
    }

    #[test]
    fn copy_from_bgra_replaces_every_byte_of_a_matching_frame() {
        let mut frame = OsrFrame::allocate(2, 2).unwrap();
        let source: Vec<u8> = (0..16).collect();
        assert_eq!(frame.copy_from_bgra(&source), Ok(()));
        assert_eq!(frame.bgra, source);

        let replacement = vec![0xAB; 16];
        assert_eq!(frame.copy_from_bgra(&replacement), Ok(()));
        assert_eq!(frame.bgra, replacement);
    }

    #[test]
    fn copy_from_bgra_rejects_wrong_length_sources_without_partial_copies() {
        let mut frame = OsrFrame::allocate(2, 2).unwrap();
        frame.copy_from_bgra(&[1; 16]).unwrap();
        for len in [0, 15, 17] {
            assert_eq!(
                frame.copy_from_bgra(&vec![2; len]),
                Err(OsrError::InvalidByteLength {
                    expected: 16,
                    actual: len,
                })
            );
            assert_eq!(frame.bgra, vec![1; 16]);
        }
    }

    #[test]
    fn overlay_pastes_a_popup_frame_and_clips_at_every_edge() {
        let mut view = OsrFrame::allocate(4, 3).unwrap();
        let popup = OsrFrame::from_bgra(2, 2, &[9; 2 * 2 * BYTES_PER_PIXEL]).unwrap();

        // Interior placement replaces exactly the popup's rectangle.
        view.overlay(&popup, 1, 1);
        for y in 0..3 {
            for x in 0..4 {
                let offset = (y * view.stride + x * BYTES_PER_PIXEL) as usize;
                let expected = if (1..3).contains(&x) && (1..3).contains(&y) {
                    9
                } else {
                    0
                };
                assert_eq!(view.bgra[offset], expected, "pixel ({x}, {y})");
            }
        }

        // A negative origin keeps only the overlapping corner.
        let mut clipped = OsrFrame::allocate(4, 3).unwrap();
        clipped.overlay(&popup, -1, -1);
        assert_eq!(clipped.bgra[0], 9);
        assert_eq!(clipped.bgra[BYTES_PER_PIXEL], 0);
        assert_eq!(clipped.bgra[(clipped.stride + BYTES_PER_PIXEL) as usize], 0);

        // A popup entirely outside the view changes nothing.
        let mut outside = OsrFrame::allocate(4, 3).unwrap();
        outside.overlay(&popup, 10, 10);
        outside.overlay(&popup, -5, 0);
        assert!(outside.bgra.iter().all(|byte| *byte == 0));
    }

    #[test]
    fn from_bgra_copies_one_exact_frame() {
        let source = vec![7; 2 * 3 * BYTES_PER_PIXEL];
        let frame = OsrFrame::from_bgra(2, 3, &source).unwrap();
        assert_eq!(frame.bgra, source);
        assert_eq!(frame.stride, 2 * BYTES_PER_PIXEL);
        assert_eq!(
            OsrFrame::from_bgra(2, 3, &[0; 4]),
            Err(OsrError::InvalidByteLength {
                expected: 2 * 3 * BYTES_PER_PIXEL,
                actual: 4,
            })
        );
    }

    #[test]
    fn modifier_bits_match_the_pinned_cef_bindings() {
        use crate::cef150;
        assert_eq!(modifiers::NONE, 0);
        assert_eq!(
            modifiers::SHIFT,
            cef150::cef_event_flags_t_EVENTFLAG_SHIFT_DOWN
        );
        assert_eq!(
            modifiers::CONTROL,
            cef150::cef_event_flags_t_EVENTFLAG_CONTROL_DOWN
        );
        assert_eq!(modifiers::ALT, cef150::cef_event_flags_t_EVENTFLAG_ALT_DOWN);
        assert_eq!(
            modifiers::COMMAND,
            cef150::cef_event_flags_t_EVENTFLAG_COMMAND_DOWN
        );
        assert_eq!(
            modifiers::LEFT_BUTTON,
            cef150::cef_event_flags_t_EVENTFLAG_LEFT_MOUSE_BUTTON
        );
    }

    #[test]
    fn mouse_events_are_view_dip_and_default_to_no_modifiers() {
        let event = OsrMouseEvent::new(12, 34);
        assert_eq!((event.x, event.y), (12, 34));
        assert_eq!(event.modifiers, modifiers::NONE);
        assert_eq!(
            event.with_modifiers(modifiers::SHIFT | modifiers::LEFT_BUTTON),
            OsrMouseEvent {
                x: 12,
                y: 34,
                modifiers: modifiers::SHIFT | modifiers::LEFT_BUTTON,
            }
        );
        assert_eq!(OsrMouseButton::default(), OsrMouseButton::Left);
    }

    #[test]
    fn key_events_carry_one_bmp_character_or_none() {
        let key = OsrKeyEvent::new(0x41, modifiers::SHIFT);
        assert_eq!(key.character, 0);
        assert!(!key.is_empty());

        let typed = OsrKeyEvent::character('A', 0x41, modifiers::SHIFT).unwrap();
        assert_eq!(typed.character, b'A' as u16);
        assert_eq!(typed.windows_key_code, 0x41);
        // Astral text is rejected instead of truncated into half a pair.
        assert_eq!(OsrKeyEvent::character('😀', 0, 0), None);
        assert!(OsrKeyEvent::default().is_empty());
    }

    #[test]
    fn utf16_units_count_a_scalar_above_the_bmp_twice() {
        assert_eq!(utf16_units(""), 0);
        assert_eq!(utf16_units("abc"), 3);
        assert_eq!(utf16_units("é"), 1);
        assert_eq!(utf16_units("你好"), 2);
        assert_eq!(utf16_units("😀"), 2);
        assert_eq!(utf16_units("a😀b"), 4);
        assert_eq!(utf16_units("🏳️‍🌈"), 6, "flag, variation selector and ZWJ");
    }

    #[test]
    fn utf16_offset_maps_bytes_and_never_splits_a_scalar() {
        let text = "aé😀b";
        assert_eq!(text.len(), 1 + 2 + 4 + 1);
        assert_eq!(utf16_offset(text, 0), 0);
        assert_eq!(utf16_offset(text, 1), 1, "after ASCII");
        assert_eq!(utf16_offset(text, 3), 2, "after the two-byte é");
        assert_eq!(utf16_offset(text, 4), 2, "inside 😀 rounds down");
        assert_eq!(utf16_offset(text, 6), 2, "inside 😀 rounds down");
        assert_eq!(utf16_offset(text, 7), 4, "one astral scalar is two units");
        assert_eq!(utf16_offset(text, 8), 5, "end of the string");
        // Past the end clamps instead of panicking.
        assert_eq!(utf16_offset(text, 99), 5);
        assert_eq!(utf16_offset("", 3), 0);
    }

    #[test]
    fn a_composition_defaults_its_caret_to_the_end_in_utf16_units() {
        let composition = OsrComposition::new("a😀");
        assert_eq!(composition.utf16_len(), 3);
        assert_eq!(composition.selection, (3, 3));
        assert_eq!(composition.validate(), Ok(()));

        let selected = OsrComposition::with_selection("你好", 0, 1);
        assert_eq!(selected.selection, (0, 1));
        assert_eq!(selected.validate(), Ok(()));
    }

    #[test]
    fn a_composition_rejects_a_selection_outside_its_text_or_reversed() {
        // The astral scalar is two units: 3 is a valid caret, 4 is not.
        assert_eq!(
            OsrComposition::with_selection("a😀", 0, 4).validate(),
            Err(OsrError::InvalidImeSelection {
                units: 3,
                from: 0,
                to: 4
            })
        );
        assert_eq!(
            OsrComposition::with_selection("ab", 2, 1).validate(),
            Err(OsrError::InvalidImeSelection {
                units: 2,
                from: 2,
                to: 1
            })
        );
        // A caret exactly at the end is the default and is valid.
        assert_eq!(
            OsrComposition::with_selection("a😀", 3, 3).validate(),
            Ok(())
        );
    }

    #[test]
    fn a_composition_is_bounded_by_its_unit_limit() {
        let at_limit = "a".repeat(MAX_COMPOSITION_UNITS);
        assert_eq!(OsrComposition::new(at_limit).validate(), Ok(()));
        let over = "a".repeat(MAX_COMPOSITION_UNITS + 1);
        assert_eq!(
            OsrComposition::new(over).validate(),
            Err(OsrError::ImeCompositionTooLong(MAX_COMPOSITION_UNITS + 1))
        );
    }

    #[test]
    fn a_range_unions_the_selected_characters_for_the_candidate_window() {
        let range = OsrImeRange::new(
            (0, 3),
            vec![
                OsrRect::new(10, 20, 12, 18),
                OsrRect::new(22, 20, 12, 18),
                OsrRect::new(34, 22, 16, 18),
            ],
        );
        assert_eq!(range.caret_rect(), Some(OsrRect::new(10, 20, 40, 20)));
    }

    #[test]
    fn an_empty_selection_uses_the_caret_character_then_the_last_one() {
        let bounds = vec![OsrRect::new(10, 20, 12, 18), OsrRect::new(22, 20, 12, 18)];
        assert_eq!(
            OsrImeRange::new((1, 1), bounds.clone()).caret_rect(),
            Some(OsrRect::new(22, 20, 12, 18))
        );
        // Past the end, the last reported character still anchors the window.
        assert_eq!(
            OsrImeRange::new((9, 9), bounds.clone()).caret_rect(),
            Some(OsrRect::new(22, 20, 12, 18))
        );
        assert_eq!(OsrImeRange::new((0, 0), Vec::new()).caret_rect(), None);
    }

    #[test]
    fn a_range_normalises_its_selection_and_ignores_empty_bounds() {
        let range = OsrImeRange::new(
            (2, 1),
            vec![OsrRect::new(0, 0, 0, 0), OsrRect::new(5, 5, 8, 9)],
        );
        assert_eq!(range.selected, (1, 2));
        // The selected rect is empty, so the first non-empty bound anchors it.
        assert_eq!(range.caret_rect(), Some(OsrRect::new(5, 5, 8, 9)));
        // An out-of-range selection clamps to the reported characters.
        assert_eq!(
            OsrImeRange::new((0, 99), vec![OsrRect::new(1, 2, 3, 4)]).caret_rect(),
            Some(OsrRect::new(1, 2, 3, 4))
        );
    }

    #[test]
    fn a_range_keeps_at_most_the_bound_limit() {
        let bounds = vec![OsrRect::new(1, 2, 3, 4); MAX_IME_BOUNDS + 10];
        let range = OsrImeRange::new((0, 0), bounds);
        assert_eq!(range.character_bounds.len(), MAX_IME_BOUNDS);
    }
}
