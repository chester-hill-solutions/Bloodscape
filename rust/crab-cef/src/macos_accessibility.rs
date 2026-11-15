//! Composes CEF's native AppKit accessibility subtree with Rune's AccessKit
//! virtual tree without replacing either tree or retaining the Rune root.
//!
//! Install after Rune has created its AccessKit adapter and before registering
//! any CEF child view. The bridge subclasses the current root class and forwards
//! the three NSAccessibility entry points to the exact IMPs it found there.

use objc2::ffi::object_setClass;
use objc2::rc::Weak;
use objc2::runtime::{AnyClass, AnyObject, ClassBuilder, Imp, Sel};
use objc2::{msg_send, sel, MainThreadMarker};
use objc2_app_kit::{
    NSAccessibilityLayoutChangedNotification, NSAccessibilityPostNotification, NSView,
};
use objc2_foundation::{NSArray, NSMutableArray, NSPoint, NSRect};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::ffi::CString;
use std::fmt;
use std::marker::PhantomData;
use std::rc::Rc;

type ChildrenImp = unsafe extern "C-unwind" fn(*mut AnyObject, Sel) -> *mut AnyObject;
type FocusImp = unsafe extern "C-unwind" fn(*mut AnyObject, Sel) -> *mut AnyObject;
type AccessibilityHitTestImp =
    unsafe extern "C-unwind" fn(*mut AnyObject, Sel, NSPoint) -> *mut AnyObject;
type PointerHitTestImp =
    unsafe extern "C-unwind" fn(*mut AnyObject, Sel, NSPoint) -> *mut AnyObject;

thread_local! {
    // AppKit accessibility callbacks are main-thread callbacks. Keeping this
    // registry thread-local means no NSView/Weak<NSView> is ever Send/Sync.
    // Keys are non-retained root addresses; AccessibilityBridge's caller owns
    // the root and must remove the bridge before releasing that owner.
    static BRIDGES: RefCell<HashMap<usize, Rc<RefCell<BridgeState>>>> = RefCell::new(HashMap::new());
}

struct BridgeState {
    previous_class: &'static AnyClass,
    bridge_class: &'static AnyClass,
    children: Imp,
    focus: Imp,
    accessibility_hit_test: Imp,
    pointer_hit_test: Imp,
    hosts: Vec<HostEntry>,
    resolving_focus: Cell<bool>,
    resolving_hit: Cell<bool>,
}

#[derive(Clone)]
struct HostEntry {
    view: Weak<NSView>,
    visible: bool,
}

/// Error returned when the existing Rune/CEF AppKit accessibility hierarchy
/// cannot be composed safely.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum AccessibilityError {
    NotMainThread,
    RootNotInWindow,
    RootReleased,
    RootAlreadyBridged,
    RootIsKvoObserved {
        actual_class: String,
        reported_class: String,
    },
    AccessKitAdapterNotInstalled {
        actual_class: String,
    },
    MissingSelector(&'static str),
    BridgeClassRegistrationFailed,
    HostNotDirectChild,
    HostInDifferentWindow,
    HostNotRegistered,
    ClassChanged {
        bridge_still_in_chain: bool,
    },
}

impl fmt::Display for AccessibilityError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotMainThread => f.write_str("accessibility bridge requires the AppKit main thread"),
            Self::RootNotInWindow => f.write_str("Rune accessibility root is not attached to a window"),
            Self::RootReleased => f.write_str("Rune accessibility root was released before bridge use"),
            Self::RootAlreadyBridged => f.write_str("Rune accessibility root already has a CEF bridge"),
            Self::RootIsKvoObserved { actual_class, reported_class } => write!(
                f,
                "Rune accessibility root is KVO-observed (actual class {actual_class}, reported class {reported_class}); refusing unsafe subclass composition"
            ),
            Self::AccessKitAdapterNotInstalled { actual_class } => write!(
                f,
                "Rune AccessKit adapter is not installed on the root (actual class {actual_class})"
            ),
            Self::MissingSelector(selector) => write!(f, "Rune root does not implement {selector}"),
            Self::BridgeClassRegistrationFailed => f.write_str("could not register CEF accessibility bridge subclass"),
            Self::HostNotDirectChild => f.write_str("CEF accessibility host is not a direct child of the Rune root"),
            Self::HostInDifferentWindow => f.write_str("CEF accessibility host is attached to a different window"),
            Self::HostNotRegistered => f.write_str("CEF accessibility host is not registered"),
            Self::ClassChanged { bridge_still_in_chain } => write!(
                f,
                "Rune root class changed while the CEF accessibility bridge was installed (bridge remains in class chain: {bridge_still_in_chain})"
            ),
        }
    }
}

impl std::error::Error for AccessibilityError {}

/// Main-thread composition of one Rune root and its live CEF child views.
///
/// This handle deliberately does not retain the root NSView. The owner of the
/// Rune window must keep it alive until `remove` completes.
pub struct AccessibilityBridge {
    root: usize,
    root_weak: Weak<NSView>,
    active: bool,
    _main_thread_only: PhantomData<Rc<()>>,
}

impl AccessibilityBridge {
    /// Install above Rune's existing AccessKit subclass.
    ///
    /// The root must already be attached to its window and AccessKit must have
    /// been initialized. KVO-observed roots are rejected because layering a new
    /// subclass above AppKit's KVO class can break observer teardown.
    pub fn install(root: &NSView) -> Result<Self, AccessibilityError> {
        let _mtm = MainThreadMarker::new().ok_or(AccessibilityError::NotMainThread)?;
        let window = root.window().ok_or(AccessibilityError::RootNotInWindow)?;
        let root_ptr = root as *const NSView as usize;
        if BRIDGES.with(|bridges| bridges.borrow().contains_key(&root_ptr)) {
            return Err(AccessibilityError::RootAlreadyBridged);
        }

        let actual_class = root.class();
        let actual_name = actual_class.name().to_string_lossy().into_owned();
        let reported_class: *const AnyClass = unsafe { msg_send![root, class] };
        if !std::ptr::eq(actual_class, unsafe { &*reported_class }) {
            return Err(AccessibilityError::RootIsKvoObserved {
                actual_class: actual_name,
                reported_class: unsafe { (&*reported_class).name().to_string_lossy().into_owned() },
            });
        }
        if !has_accesskit_class(actual_class) {
            return Err(AccessibilityError::AccessKitAdapterNotInstalled {
                actual_class: actual_name,
            });
        }

        let children_sel = sel!(accessibilityChildren);
        let focus_sel = sel!(accessibilityFocusedUIElement);
        let hit_sel = sel!(accessibilityHitTest:);
        let children = actual_class
            .instance_method(children_sel)
            .ok_or(AccessibilityError::MissingSelector("accessibilityChildren"))?;
        let focus =
            actual_class
                .instance_method(focus_sel)
                .ok_or(AccessibilityError::MissingSelector(
                    "accessibilityFocusedUIElement",
                ))?;
        let accessibility_hit_test = actual_class
            .instance_method(hit_sel)
            .ok_or(AccessibilityError::MissingSelector("accessibilityHitTest:"))?;
        let pointer_hit_test = actual_class
            .instance_method(sel!(hitTest:))
            .ok_or(AccessibilityError::MissingSelector("hitTest:"))?;

        let bridge_class = bridge_subclass(actual_class)?;
        let state = Rc::new(RefCell::new(BridgeState {
            previous_class: actual_class,
            bridge_class,
            children: children.implementation(),
            focus: focus.implementation(),
            accessibility_hit_test: accessibility_hit_test.implementation(),
            pointer_hit_test: pointer_hit_test.implementation(),
            hosts: Vec::new(),
            resolving_focus: Cell::new(false),
            resolving_hit: Cell::new(false),
        }));
        BRIDGES.with(|bridges| {
            bridges.borrow_mut().insert(root_ptr, state);
        });
        let previous =
            unsafe { object_setClass(root as *const NSView as *mut AnyObject, bridge_class) };
        if previous != actual_class as *const AnyClass {
            unsafe { object_setClass(root as *const NSView as *mut AnyObject, previous) };
            BRIDGES.with(|bridges| {
                bridges.borrow_mut().remove(&root_ptr);
            });
            return Err(AccessibilityError::ClassChanged {
                bridge_still_in_chain: false,
            });
        }
        post_layout_changed(root);
        drop(window);
        Ok(Self {
            root: root_ptr,
            root_weak: Weak::new(root),
            active: true,
            _main_thread_only: PhantomData,
        })
    }

    /// Register a CEF native view after it is attached directly below the Rune
    /// root. The registry stores a zeroing weak reference, never the browser
    /// view's owning reference.
    pub fn register_host(&mut self, host: &NSView) -> Result<(), AccessibilityError> {
        self.ensure_main_thread()?;
        let root = self.root_view()?;
        if unsafe { host.superview() }.is_none_or(|parent| !std::ptr::eq(&*parent, &*root)) {
            return Err(AccessibilityError::HostNotDirectChild);
        }
        if !same_window(&root, host) {
            return Err(AccessibilityError::HostInDifferentWindow);
        }
        let Some(state) = state_for(self.root) else {
            return Err(AccessibilityError::RootAlreadyBridged);
        };
        let existing = state.borrow().hosts.clone();
        let mut live_existing = Vec::with_capacity(existing.len());
        let mut already_registered = false;
        for candidate in existing {
            if let Some(view) = candidate.view.load() {
                already_registered |= std::ptr::eq(&*view, host);
                live_existing.push(candidate);
            }
        }
        if !already_registered {
            live_existing.push(HostEntry {
                view: Weak::new(host),
                visible: true,
            });
        }
        state.borrow_mut().hosts = live_existing;
        if already_registered {
            return Ok(());
        }
        post_layout_changed(&root);
        Ok(())
    }

    /// Unregister a browser view before CEF removes/releases it.
    pub fn unregister_host(&mut self, host: &NSView) -> Result<(), AccessibilityError> {
        self.ensure_main_thread()?;
        let root = self.root_view()?;
        let Some(state) = state_for(self.root) else {
            return Err(AccessibilityError::RootAlreadyBridged);
        };
        let existing = state.borrow().hosts.clone();
        let mut kept = Vec::with_capacity(existing.len());
        let mut removed = false;
        for candidate in existing {
            if let Some(view) = candidate.view.load() {
                if std::ptr::eq(&*view, host) {
                    removed = true;
                } else {
                    kept.push(candidate);
                }
            }
        }
        if !removed {
            return Err(AccessibilityError::HostNotRegistered);
        }
        state.borrow_mut().hosts = kept;
        post_layout_changed(&root);
        Ok(())
    }

    /// Conceal or reveal an attached CEF view while leaving it in the AppKit
    /// hierarchy. Setting `hidden` on a CEF view can discard Chromium's native
    /// accessibility cache while a paused renderer cannot rebuild it.
    pub fn set_host_visible(
        &mut self,
        host: &NSView,
        visible: bool,
    ) -> Result<(), AccessibilityError> {
        self.ensure_main_thread()?;
        let root = self.root_view()?;
        let Some(state) = state_for(self.root) else {
            return Err(AccessibilityError::RootAlreadyBridged);
        };
        let existing = state.borrow().hosts.clone();
        let mut found = false;
        let mut changed = false;
        let mut updated = Vec::with_capacity(existing.len());
        for mut entry in existing {
            if entry
                .view
                .load()
                .is_some_and(|candidate| std::ptr::eq(&*candidate, host))
            {
                found = true;
                changed |= entry.visible != visible;
                entry.visible = visible;
                updated.push(entry);
            } else if entry.view.load().is_some() {
                updated.push(entry);
            }
        }
        if !found {
            return Err(AccessibilityError::HostNotRegistered);
        }
        state.borrow_mut().hosts = updated;
        if !changed {
            return Ok(());
        }
        let alpha = if visible { 1.0f64 } else { 0.0f64 };
        unsafe {
            let _: () = msg_send![host, setAlphaValue: alpha];
            let _: () = msg_send![host, setAccessibilityHidden: !visible];
        }
        post_layout_changed(&root);
        Ok(())
    }

    /// Restore the exact pre-bridge class. If a later subclass is above this
    /// bridge, make the bridge inert and keep its saved forwarders alive: the
    /// captured AccessKit IMP checks its own cleared association after adapter
    /// teardown and forwards to the original Winit implementation.
    pub fn remove(mut self) -> Result<(), AccessibilityError> {
        let result = self.remove_inner();
        self.active = false;
        result
    }

    fn ensure_main_thread(&self) -> Result<(), AccessibilityError> {
        MainThreadMarker::new()
            .map(|_| ())
            .ok_or(AccessibilityError::NotMainThread)
    }

    fn root_view(&self) -> Result<objc2::rc::Retained<NSView>, AccessibilityError> {
        self.root_weak
            .load()
            .ok_or(AccessibilityError::RootReleased)
    }

    fn remove_inner(&mut self) -> Result<(), AccessibilityError> {
        self.ensure_main_thread()?;
        let Some(root) = self.root_weak.load() else {
            BRIDGES.with(|bridges| {
                bridges.borrow_mut().remove(&self.root);
            });
            return Ok(());
        };
        let Some(state) = state_for(self.root) else {
            return Ok(());
        };
        let (previous, bridge) = {
            let mut state = state.borrow_mut();
            state.hosts.clear();
            (state.previous_class, state.bridge_class)
        };
        let actual = root.class();
        let result = if std::ptr::eq(actual, bridge) {
            let previous_actual = unsafe { object_setClass(self.root as *mut AnyObject, previous) };
            BRIDGES.with(|bridges| {
                bridges.borrow_mut().remove(&self.root);
            });
            if previous_actual == bridge as *const AnyClass {
                Ok(())
            } else {
                Err(AccessibilityError::ClassChanged {
                    bridge_still_in_chain: false,
                })
            }
        } else {
            let still_in_chain = class_descends_from(actual, bridge);
            if !still_in_chain {
                BRIDGES.with(|bridges| {
                    bridges.borrow_mut().remove(&self.root);
                });
            }
            Err(AccessibilityError::ClassChanged {
                bridge_still_in_chain: still_in_chain,
            })
        };
        post_layout_changed(&root);
        result
    }
}

impl Drop for AccessibilityBridge {
    fn drop(&mut self) {
        if self.active {
            let _ = self.remove_inner();
            self.active = false;
        }
    }
}

fn bridge_subclass(parent: &'static AnyClass) -> Result<&'static AnyClass, AccessibilityError> {
    let class_name = format!("CrabRustAXBridge_{}", parent.name().to_string_lossy());
    let name =
        CString::new(class_name).map_err(|_| AccessibilityError::BridgeClassRegistrationFailed)?;
    if let Some(existing) = AnyClass::get(&name) {
        if existing
            .superclass()
            .is_some_and(|superclass| std::ptr::eq(superclass, parent))
        {
            return Ok(existing);
        }
        return Err(AccessibilityError::BridgeClassRegistrationFailed);
    }
    let Some(mut builder) = ClassBuilder::new(&name, parent) else {
        return AnyClass::get(&name).ok_or(AccessibilityError::BridgeClassRegistrationFailed);
    };
    // SAFETY: These methods use the exact AppKit selector signatures. The
    // method-encoding verifier in objc2 checks them against the parent class.
    unsafe {
        builder.add_method(
            sel!(accessibilityChildren),
            bridge_children as extern "C" fn(_, _) -> _,
        );
        builder.add_method(
            sel!(accessibilityFocusedUIElement),
            bridge_focus as extern "C" fn(_, _) -> _,
        );
        builder.add_method(
            sel!(accessibilityHitTest:),
            bridge_hit_test as extern "C" fn(_, _, _) -> _,
        );
        builder.add_method(
            sel!(hitTest:),
            bridge_pointer_hit_test as extern "C" fn(_, _, _) -> _,
        );
    }
    Ok(builder.register())
}

fn has_accesskit_class(mut class: &'static AnyClass) -> bool {
    loop {
        if accesskit_class_name(&class.name().to_string_lossy()) {
            return true;
        }
        let Some(parent) = class.superclass() else {
            return false;
        };
        class = parent;
    }
}

fn class_descends_from(mut class: &'static AnyClass, expected: &'static AnyClass) -> bool {
    loop {
        if std::ptr::eq(class, expected) {
            return true;
        }
        let Some(parent) = class.superclass() else {
            return false;
        };
        class = parent;
    }
}

fn state_for(root: usize) -> Option<Rc<RefCell<BridgeState>>> {
    BRIDGES.with(|bridges| bridges.borrow().get(&root).cloned())
}

fn post_layout_changed(root: &NSView) {
    // SAFETY: NSView is a valid accessibility element and notification is the
    // AppKit-provided layout-changed notification constant.
    unsafe { NSAccessibilityPostNotification(root, NSAccessibilityLayoutChangedNotification) };
}

fn same_window(root: &NSView, host: &NSView) -> bool {
    let Some(root_window) = root.window() else {
        return false;
    };
    host.window()
        .is_some_and(|host_window| std::ptr::eq(&*root_window, &*host_window))
}

fn alpha_value(host: &NSView) -> f64 {
    let value: f64 = unsafe { msg_send![host, alphaValue] };
    value
}

fn live_hosts_from_weak(root: &NSView, hosts: &[HostEntry]) -> Vec<objc2::rc::Retained<NSView>> {
    hosts
        .iter()
        .filter(|entry| entry.visible)
        .filter_map(|entry| entry.view.load())
        .filter(|host| {
            unsafe { host.superview() }.is_some_and(|parent| std::ptr::eq(&*parent, root))
                && same_window(root, host)
                && !host.isHiddenOrHasHiddenAncestor()
                && alpha_value(host) > 0.0
        })
        .collect()
}

extern "C" fn bridge_children(this: &AnyObject, selector: Sel) -> *mut AnyObject {
    let this_ptr = this as *const AnyObject as *mut AnyObject;
    let Some(state) = state_for(this_ptr as usize) else {
        return std::ptr::null_mut();
    };
    let children = state.borrow().children;
    let children: ChildrenImp = unsafe { std::mem::transmute(children) };
    let original = unsafe { children(this_ptr, selector) };
    let root = unsafe { &*(this_ptr as *const NSView) };
    let weak_hosts = state.borrow().hosts.clone();
    let hosts = live_hosts_from_weak(root, &weak_hosts);
    if hosts.is_empty() {
        return original;
    }
    let combined = if original.is_null() {
        NSMutableArray::<AnyObject>::array()
    } else {
        let original_array = unsafe { &*(original as *const NSArray<AnyObject>) };
        NSMutableArray::<AnyObject>::arrayWithArray(original_array)
    };
    for host in hosts {
        let host_ptr = RetainedView::ptr(&host);
        let child_addresses: Vec<usize> = (0..combined.count())
            .map(|index| RetainedView::ptr(&combined.objectAtIndex(index)) as usize)
            .collect();
        for duplicate in deduplicated_host_positions(&child_addresses, host_ptr as usize)
            .into_iter()
            .rev()
        {
            combined.removeObjectAtIndex(duplicate);
        }
        if !child_addresses
            .iter()
            .any(|address| *address == host_ptr as usize)
        {
            combined.addObject(&host);
        }
    }
    objc2::rc::Retained::autorelease_ptr(combined).cast()
}

extern "C" fn bridge_focus(this: &AnyObject, selector: Sel) -> *mut AnyObject {
    let this_ptr = this as *const AnyObject as *mut AnyObject;
    let Some(state) = state_for(this_ptr as usize) else {
        return std::ptr::null_mut();
    };
    let (focus_imp, hosts, resolving) = {
        let state = state.borrow();
        (
            state.focus,
            state.hosts.clone(),
            state.resolving_focus.replace(true),
        )
    };
    if resolving {
        return std::ptr::null_mut();
    }
    let root = unsafe { &*(this_ptr as *const NSView) };
    let focused = root
        .window()
        .and_then(|window| window.firstResponder())
        .and_then(|responder| {
            let responder_view = responder.downcast_ref::<NSView>()?;
            live_hosts_from_weak(root, &hosts)
                .into_iter()
                .find(|host| {
                    std::ptr::eq(&**host, responder_view) || responder_view.isDescendantOf(host)
                })?;
            let result: *mut AnyObject =
                unsafe { msg_send![&*responder, accessibilityFocusedUIElement] };
            (!result.is_null() && result != this_ptr).then_some(result)
        });
    let result = if let Some(focused) = focused {
        focused
    } else {
        let focus: FocusImp = unsafe { std::mem::transmute(focus_imp) };
        unsafe { focus(this_ptr, selector) }
    };
    state.borrow().resolving_focus.set(false);
    result
}

extern "C" fn bridge_hit_test(this: &AnyObject, selector: Sel, point: NSPoint) -> *mut AnyObject {
    let this_ptr = this as *const AnyObject as *mut AnyObject;
    let Some(state) = state_for(this_ptr as usize) else {
        return std::ptr::null_mut();
    };
    let (hit_imp, hosts, resolving) = {
        let state = state.borrow();
        (
            state.accessibility_hit_test,
            state.hosts.clone(),
            state.resolving_hit.replace(true),
        )
    };
    if resolving {
        return std::ptr::null_mut();
    }
    let root = unsafe { &*(this_ptr as *const NSView) };
    let result = native_hit_test(root, &hosts, point).unwrap_or_else(|| {
        let hit_test: AccessibilityHitTestImp = unsafe { std::mem::transmute(hit_imp) };
        unsafe { hit_test(this_ptr, selector, point) }
    });
    state.borrow().resolving_hit.set(false);
    result
}

fn native_hit_test(
    root: &NSView,
    hosts: &[HostEntry],
    screen_point: NSPoint,
) -> Option<*mut AnyObject> {
    let window = root.window()?;
    let live = live_hosts_from_weak(root, hosts);
    let subviews = root.subviews();
    for index in (0..subviews.count()).rev() {
        let child = subviews.objectAtIndex(index);
        let Some(host) = live.iter().find(|host| std::ptr::eq(&***host, &*child)) else {
            continue;
        };
        let host_rect: NSRect = host.convertRect_toView(host.bounds(), None);
        let screen_rect = window.convertRectToScreen(host_rect);
        if !rect_contains(screen_rect, screen_point) {
            continue;
        }
        let window_point = window.convertPointFromScreen(screen_point);
        let root_point = root.convertPoint_fromView(window_point, None);
        let deepest = host.hitTest(root_point).unwrap_or_else(|| host.clone());
        let hit: *mut AnyObject =
            unsafe { msg_send![&*deepest, accessibilityHitTest: screen_point] };
        if !hit.is_null() && hit != root as *const NSView as *mut AnyObject {
            return Some(hit);
        }
    }
    None
}

extern "C" fn bridge_pointer_hit_test(
    this: &AnyObject,
    selector: Sel,
    point: NSPoint,
) -> *mut AnyObject {
    let this_ptr = this as *const AnyObject as *mut AnyObject;
    let Some(state) = state_for(this_ptr as usize) else {
        return std::ptr::null_mut();
    };
    let (hit_imp, hosts) = {
        let state = state.borrow();
        (state.pointer_hit_test, state.hosts.clone())
    };
    let root = unsafe { &*(this_ptr as *const NSView) };
    let hit_test: PointerHitTestImp = unsafe { std::mem::transmute(hit_imp) };
    let original = unsafe { hit_test(this_ptr, selector, point) };
    if original.is_null() {
        return original;
    }
    let concealed = hosts
        .iter()
        .filter(|entry| !entry.visible)
        .filter_map(|entry| {
            entry.view.load().filter(|host| {
                unsafe { host.superview() }.is_some_and(|parent| std::ptr::eq(&*parent, root))
                    && same_window(root, host)
            })
        })
        .collect::<Vec<_>>();
    let original_view = unsafe { &*(original as *const NSView) };
    if !concealed
        .iter()
        .any(|host| std::ptr::eq(&**host, original_view) || original_view.isDescendantOf(host))
    {
        return original;
    }

    // NSView.hitTest: takes a point in the receiver's superview coordinates.
    // Convert the root's input point to root-local coordinates for each direct
    // child, skip logically concealed CEF hosts, and preserve the topmost
    // remaining AppKit sibling (including visible tabs or Rune controls).
    let root_superview = unsafe { root.superview() };
    let root_point = root.convertPoint_fromView(point, root_superview.as_deref());
    let subviews = root.subviews();
    for index in (0..subviews.count()).rev() {
        let child = subviews.objectAtIndex(index);
        if concealed.iter().any(|host| std::ptr::eq(&**host, &*child)) {
            continue;
        }
        if let Some(hit) = child.hitTest(root_point) {
            return objc2::rc::Retained::autorelease_ptr(hit).cast();
        }
    }
    this_ptr
}

fn rect_contains(rect: NSRect, point: NSPoint) -> bool {
    point.x >= rect.origin.x
        && point.y >= rect.origin.y
        && point.x <= rect.origin.x + rect.size.width
        && point.y <= rect.origin.y + rect.size.height
}

struct RetainedView;

impl RetainedView {
    fn ptr<T: objc2::Message + ?Sized>(view: &objc2::rc::Retained<T>) -> *const AnyObject {
        objc2::rc::Retained::as_ptr(view).cast()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_accesskit_subclass_names_match() {
        assert!(accesskit_class_name("AccessKitSubclassOfWinitView"));
        assert!(!accesskit_class_name(
            "NSKVONotifying_AccessKitSubclassOfWinitView"
        ));
        assert!(!accesskit_class_name("WinitView"));
    }

    #[test]
    fn host_tree_deduplication_is_identity_based() {
        let host = 17usize;
        let other = 19usize;
        assert_eq!(
            deduplicated_host_positions(&[host, other, host], host),
            vec![2]
        );
        assert_eq!(
            deduplicated_host_positions(&[other], host),
            Vec::<usize>::new()
        );
    }

    #[test]
    fn hit_test_rect_uses_inclusive_screen_edges() {
        let rect = NSRect::new(
            NSPoint::new(10.0, 20.0),
            objc2_foundation::NSSize::new(30.0, 40.0),
        );
        assert!(rect_contains(rect, NSPoint::new(10.0, 20.0)));
        assert!(rect_contains(rect, NSPoint::new(40.0, 60.0)));
        assert!(!rect_contains(rect, NSPoint::new(41.0, 60.0)));
    }
}

fn accesskit_class_name(name: &str) -> bool {
    name.starts_with("AccessKitSubclassOf")
}

fn deduplicated_host_positions(children: &[usize], host: usize) -> Vec<usize> {
    let mut found = false;
    children
        .iter()
        .enumerate()
        .filter_map(|(index, child)| {
            if *child != host {
                return None;
            }
            if found {
                Some(index)
            } else {
                found = true;
                None
            }
        })
        .collect()
}
