//! Minimal Rust implementation of CEF's required macOS application contract.
//!
//! This installs only an `NSApplication` subclass and the CEF application
//! protocols. CEF initialization, message pumping, termination policy, and
//! browser ownership remain separate responsibilities.

use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::CStr;
use std::ffi::CString;
use std::fmt;
use std::marker::PhantomData;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::{collections::VecDeque, sync::atomic::AtomicIsize};

use objc2::ffi::object_setClass;
use objc2::msg_send;
use objc2::rc::{Retained, Weak};
use objc2::runtime::{
    AnyClass, AnyObject, AnyProtocol, Bool, ClassBuilder, NSObjectProtocol, ProtocolBuilder, Sel,
};
use objc2::MainThreadMarker;
use objc2::{sel, ClassType, MainThreadOnly};
use objc2_app_kit::{
    NSApplication, NSEvent, NSEventModifierFlags, NSEventType, NSMenu, NSMenuItem, NSWindow,
};
use objc2_foundation::{NSObject, NSString};

const APPLICATION_CLASS_NAME: &CStr = c"CrabCefRustApplication";
const CR_APP_PROTOCOL_NAME: &CStr = c"CrAppProtocol";
const CR_APP_CONTROL_PROTOCOL_NAME: &CStr = c"CrAppControlProtocol";
const CEF_APP_PROTOCOL_NAME: &CStr = c"CefAppProtocol";

// There is exactly one NSApplication and all CEF send-event calls are on the
// AppKit thread. Atomic storage keeps the Objective-C IMP free of Rust aliasing
// assumptions while remaining safe if a diagnostic reads the flag concurrently.
static HANDLING_SEND_EVENT: AtomicBool = AtomicBool::new(false);
static TERMINATION_REQUESTED: AtomicBool = AtomicBool::new(false);
static ALLOW_TERMINATION: AtomicBool = AtomicBool::new(false);
static HOST_WINDOW_NUMBER: AtomicIsize = AtomicIsize::new(-1);
static MAINLOOP_WAKER: OnceLock<Mutex<Option<Arc<dyn Fn() + Send + Sync>>>> = OnceLock::new();
static APPLICATION_COMMANDS: OnceLock<Mutex<VecDeque<ApplicationCommand>>> = OnceLock::new();
static NEXT_CLOSE_DELEGATE_CLASS: AtomicIsize = AtomicIsize::new(1);

thread_local! {
    // The delegate subclass and callbacks are AppKit main-thread-only. Keep
    // records keyed by the retained Winit delegate's identity, never Send them.
    static WINDOW_CLOSE_GUARDS: RefCell<HashMap<usize, Rc<WindowCloseState>>> = RefCell::new(HashMap::new());
    // Registered Objective-C classes outlive any particular guard. This lets
    // an intercepted IMP forward to its original Winit IMP even if a later
    // KVO/dynamic subclass becomes the delegate's reported class.
    static WINDOW_CLOSE_CLASS_FORWARDERS: RefCell<HashMap<usize, WindowShouldCloseImp>> = RefCell::new(HashMap::new());
}

/// Focused-browser shortcuts intercepted only for the registered Rune host window.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ApplicationCommand {
    FocusLocation,
    FocusFind,
    NewTab,
    CloseTab,
    Reload,
    ChangeProfile,
    NewProfile,
    Quit,
}

type WindowShouldCloseImp =
    unsafe extern "C-unwind" fn(&AnyObject, Sel, Option<&AnyObject>) -> Bool;

struct WindowCloseState {
    target_window: usize,
    original_window_should_close: WindowShouldCloseImp,
}

/// Errors while installing or removing the per-window close-request seam.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum WindowCloseGuardError {
    NotMainThread,
    WindowHasNoDelegate,
    DelegateIsNotObject,
    DelegateAlreadyIntercepted,
    MissingWindowShouldClose,
    IncompatibleWindowShouldClose,
    DelegateSubclassRegistrationFailed,
    DelegateClassChanged,
    DelegateReplaced,
}

impl fmt::Display for WindowCloseGuardError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotMainThread => f.write_str("native window close interception requires the AppKit main thread"),
            Self::WindowHasNoDelegate => f.write_str("Rune NSWindow has no delegate to intercept"),
            Self::DelegateIsNotObject => f.write_str("Rune NSWindow delegate is not a live Objective-C object"),
            Self::DelegateAlreadyIntercepted => f.write_str("Rune NSWindow delegate already has a close interceptor"),
            Self::MissingWindowShouldClose => f.write_str("Rune NSWindow delegate does not implement windowShouldClose:"),
            Self::IncompatibleWindowShouldClose => f.write_str("Rune NSWindow delegate has an incompatible windowShouldClose: ABI"),
            Self::DelegateSubclassRegistrationFailed => f.write_str("could not register per-instance Rune window delegate subclass"),
            Self::DelegateClassChanged => f.write_str("Rune NSWindow delegate class changed during close-interceptor installation or removal"),
            Self::DelegateReplaced => f.write_str("Rune NSWindow delegate was replaced before close-interceptor removal"),
        }
    }
}

impl std::error::Error for WindowCloseGuardError {}

/// Intercepts close requests for exactly one Rune window before Winit can turn
/// them into `CloseRequested` and hide the window. The delegate is retained so
/// its subclass remains valid; the window reference is weak to avoid a cycle.
pub struct NativeWindowCloseGuard {
    window: Weak<NSWindow>,
    delegate: Retained<AnyObject>,
    delegate_address: usize,
    original_class: &'static AnyClass,
    intercepted_class: &'static AnyClass,
    active: bool,
    _main_thread_only: PhantomData<Rc<()>>,
}

impl NativeWindowCloseGuard {
    /// Install on the existing Winit delegate without replacing its other
    /// window callbacks. The attached window's close button/menu requests are
    /// translated into the normal `Quit` command and always vetoed at AppKit.
    pub fn install(window: &NSWindow) -> Result<Self, WindowCloseGuardError> {
        let _mtm = MainThreadMarker::new().ok_or(WindowCloseGuardError::NotMainThread)?;
        let delegate = window
            .delegate()
            .ok_or(WindowCloseGuardError::WindowHasNoDelegate)?;
        let delegate_pointer = Retained::as_ptr(&delegate).cast::<AnyObject>().cast_mut();
        let retained_delegate = unsafe { Retained::<AnyObject>::retain(delegate_pointer) }
            .ok_or(WindowCloseGuardError::DelegateIsNotObject)?;
        let delegate_address = Retained::as_ptr(&retained_delegate) as usize;
        if WINDOW_CLOSE_GUARDS.with(|guards| guards.borrow().contains_key(&delegate_address)) {
            return Err(WindowCloseGuardError::DelegateAlreadyIntercepted);
        }

        let original_class = retained_delegate.class();
        let selector = sel!(windowShouldClose:);
        let method = original_class
            .instance_method(selector)
            .ok_or(WindowCloseGuardError::MissingWindowShouldClose)?;
        if original_class
            .verify_sel::<(Option<&AnyObject>,), Bool>(selector)
            .is_err()
        {
            return Err(WindowCloseGuardError::IncompatibleWindowShouldClose);
        }
        let original_window_should_close = method.implementation();
        let original_window_should_close: WindowShouldCloseImp =
            unsafe { std::mem::transmute(original_window_should_close) };
        let intercepted_class =
            close_delegate_subclass(original_class, original_window_should_close)?;
        let state = Rc::new(WindowCloseState {
            target_window: window as *const NSWindow as usize,
            original_window_should_close,
        });
        WINDOW_CLOSE_GUARDS.with(|guards| {
            guards.borrow_mut().insert(delegate_address, state);
        });

        let previous = unsafe {
            object_setClass(
                Retained::as_ptr(&retained_delegate).cast_mut(),
                intercepted_class,
            )
        };
        if previous != original_class as *const AnyClass {
            unsafe { object_setClass(Retained::as_ptr(&retained_delegate).cast_mut(), previous) };
            WINDOW_CLOSE_GUARDS.with(|guards| {
                guards.borrow_mut().remove(&delegate_address);
            });
            return Err(WindowCloseGuardError::DelegateClassChanged);
        }

        eprintln!(
            "crab-cef: native close interceptor installed window={} delegate_class={}",
            window.windowNumber(),
            intercepted_class.name().to_string_lossy()
        );
        Ok(Self {
            window: Weak::new(window),
            delegate: retained_delegate,
            delegate_address,
            original_class,
            intercepted_class,
            active: true,
            _main_thread_only: PhantomData,
        })
    }

    /// Restore the original Winit class before the Rune window or CEF runtime
    /// is torn down. A delegate replacement is reported instead of mutating an
    /// unrelated object.
    pub fn remove(mut self) -> Result<(), WindowCloseGuardError> {
        let result = self.remove_inner();
        self.active = false;
        result
    }

    fn remove_inner(&mut self) -> Result<(), WindowCloseGuardError> {
        let _mtm = MainThreadMarker::new().ok_or(WindowCloseGuardError::NotMainThread)?;
        if let Some(window) = self.window.load() {
            let still_delegate = window.delegate().is_some_and(|delegate| {
                Retained::as_ptr(&delegate).cast::<AnyObject>() == Retained::as_ptr(&self.delegate)
            });
            if !still_delegate {
                WINDOW_CLOSE_GUARDS.with(|guards| {
                    guards.borrow_mut().remove(&self.delegate_address);
                });
                return Err(WindowCloseGuardError::DelegateReplaced);
            }
        }

        let actual_class = self.delegate.class();
        if std::ptr::eq(actual_class, self.intercepted_class) {
            let previous = unsafe {
                object_setClass(
                    Retained::as_ptr(&self.delegate).cast_mut(),
                    self.original_class,
                )
            };
            if previous != self.intercepted_class as *const AnyClass {
                WINDOW_CLOSE_GUARDS.with(|guards| {
                    guards.borrow_mut().remove(&self.delegate_address);
                });
                return Err(WindowCloseGuardError::DelegateClassChanged);
            }
        } else {
            WINDOW_CLOSE_GUARDS.with(|guards| {
                guards.borrow_mut().remove(&self.delegate_address);
            });
            return Err(WindowCloseGuardError::DelegateClassChanged);
        }
        WINDOW_CLOSE_GUARDS.with(|guards| {
            guards.borrow_mut().remove(&self.delegate_address);
        });
        eprintln!("crab-cef: native close interceptor removed");
        Ok(())
    }
}

impl Drop for NativeWindowCloseGuard {
    fn drop(&mut self) {
        if self.active {
            let _ = self.remove_inner();
            self.active = false;
        }
    }
}

/// Runtime facts verified after installing the Rust-owned application class.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ApplicationContract {
    pub class_name: String,
    pub conforms_to_cef_app_protocol: bool,
    pub handling_send_event: bool,
}

/// Failure to install or validate the process-wide CEF application contract.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ApplicationInstallError {
    NotMainThread,
    ProtocolRegistrationFailed(&'static str),
    ProtocolHierarchyMismatch(&'static str),
    ClassRegistrationFailed,
    ExistingApplicationHasWrongClass { actual: String },
    ClassSuperclassMismatch,
    ClassMethodMismatch(&'static str),
    ApplicationDoesNotConformToCefProtocol,
}

impl fmt::Display for ApplicationInstallError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotMainThread => f.write_str("CEF NSApplication must be installed on the main thread"),
            Self::ProtocolRegistrationFailed(name) => write!(f, "could not register Objective-C protocol {name}"),
            Self::ProtocolHierarchyMismatch(name) => write!(f, "Objective-C protocol {name} has an incompatible hierarchy"),
            Self::ClassRegistrationFailed => f.write_str("could not register CrabCefRustApplication"),
            Self::ExistingApplicationHasWrongClass { actual } => write!(f, "NSApplication already exists as {actual}; CEF requires CrabCefRustApplication from process startup"),
            Self::ClassSuperclassMismatch => f.write_str("CrabCefRustApplication does not directly subclass NSApplication"),
            Self::ClassMethodMismatch(selector) => write!(f, "CrabCefRustApplication has an incompatible {selector} method"),
            Self::ApplicationDoesNotConformToCefProtocol => f.write_str("shared NSApplication does not conform to CefAppProtocol"),
        }
    }
}

impl std::error::Error for ApplicationInstallError {}

/// Registers and installs the Rust Objective-C subclass required by CEF.
///
/// Call this on the main thread before Rune/winit constructs its event loop or
/// any other code obtains the shared `NSApplication`. Existing incompatible
/// application instances are rejected rather than replaced.
const MENU_TARGET_CLASS_NAME: &std::ffi::CStr = c"CrabCefMenuTarget";
static PROFILE_MENU_INSTALLED: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);
thread_local! {
    // AppKit menu targets are unowned; the application keeps this one alive for
    // its lifetime, never crossing a thread.
    static MENU_TARGET: RefCell<Option<Retained<AnyObject>>> = const { RefCell::new(None) };
}

extern "C" fn menu_change_profile(_: &AnyObject, _: Sel, _: Option<&AnyObject>) {
    queue_menu_command(ApplicationCommand::ChangeProfile);
}

extern "C" fn menu_new_profile(_: &AnyObject, _: Sel, _: Option<&AnyObject>) {
    queue_menu_command(ApplicationCommand::NewProfile);
}

fn menu_target_class() -> &'static AnyClass {
    if let Some(class) = AnyClass::get(MENU_TARGET_CLASS_NAME) {
        return class;
    }
    let mut builder = ClassBuilder::new(MENU_TARGET_CLASS_NAME, NSObject::class())
        .expect("CrabCefMenuTarget class name is unique");
    // SAFETY: Both methods use Objective-C's exact action ABI: id(id, SEL, id).
    unsafe {
        builder.add_method(
            sel!(changeProfile:),
            menu_change_profile as extern "C" fn(_, _, _),
        );
        builder.add_method(
            sel!(newProfile:),
            menu_new_profile as extern "C" fn(_, _, _),
        );
    }
    builder.register()
}

/// Adds a "Profile" menu to the application menu bar. Rune installs its
/// standard menus before the window callback, so this appends rather than
/// replacing them. Returns false off the main thread, before a menu exists, or
/// when installation failed; the switcher remains reachable from the sidebar
/// and ⌘⇧P either way.
pub fn install_profile_menu() -> bool {
    let Some(mtm) = MainThreadMarker::new() else {
        return false;
    };
    let application = NSApplication::sharedApplication(mtm);
    let Some(root) = application.mainMenu() else {
        eprintln!("crab-cef: no application menu to extend");
        return false;
    };
    if PROFILE_MENU_INSTALLED.swap(true, Ordering::SeqCst) {
        return true;
    }
    let target: Retained<AnyObject> = unsafe { msg_send![menu_target_class(), new] };
    MENU_TARGET.with(|slot| *slot.borrow_mut() = Some(target.clone()));

    let change = unsafe {
        NSMenuItem::initWithTitle_action_keyEquivalent(
            NSMenuItem::alloc(mtm),
            &NSString::from_str("Change Profile…"),
            Some(sel!(changeProfile:)),
            &NSString::from_str("p"),
        )
    };
    // SAFETY: The target outlives the menu item (kept in MENU_TARGET) and both
    // live on the main thread.
    unsafe { change.setTarget(Some(&*target)) };
    change
        .setKeyEquivalentModifierMask(NSEventModifierFlags::Command | NSEventModifierFlags::Shift);
    let new = unsafe {
        NSMenuItem::initWithTitle_action_keyEquivalent(
            NSMenuItem::alloc(mtm),
            &NSString::from_str("New Profile…"),
            Some(sel!(newProfile:)),
            &NSString::from_str(""),
        )
    };
    // SAFETY: Same target lifetime and thread as the item above.
    unsafe { new.setTarget(Some(&*target)) };

    let menu = NSMenu::initWithTitle(NSMenu::alloc(mtm), &NSString::from_str("Profile"));
    menu.addItem(&change);
    menu.addItem(&new);
    let holder = NSMenuItem::new(mtm);
    holder.setTitle(&NSString::from_str("Profile"));
    holder.setSubmenu(Some(&menu));
    root.addItem(&holder);
    eprintln!("crab-cef: profile menu installed");
    true
}

pub fn install_cef_application() -> Result<ApplicationContract, ApplicationInstallError> {
    let mtm = MainThreadMarker::new().ok_or(ApplicationInstallError::NotMainThread)?;
    let cef_protocol = register_cef_protocols()?;
    let class = application_class(cef_protocol)?;

    // Dispatch through the subclass receiver, matching CEFApplication.install.
    // AppKit can expose an `NSKVONotifying_` runtime subclass after KVO is
    // installed, so accept descendants while rejecting the plain or unrelated
    // NSApplication classes.
    let application: Retained<NSApplication> = unsafe { msg_send![class, sharedApplication] };
    let actual_class = application.class();
    if !is_class_or_subclass(actual_class, class) {
        return Err(ApplicationInstallError::ExistingApplicationHasWrongClass {
            actual: actual_class.name().to_string_lossy().into_owned(),
        });
    }

    let conforms = application.conformsToProtocol(cef_protocol)
        && class_hierarchy_conforms_to(actual_class, cef_protocol);
    if !conforms {
        return Err(ApplicationInstallError::ApplicationDoesNotConformToCefProtocol);
    }

    // Confirm that the selectors remain callable through the actual runtime
    // class, and sample the initial flag through the Objective-C instance.
    verify_class_methods(actual_class)?;
    let handling: Bool = unsafe { msg_send![&*application, isHandlingSendEvent] };
    let _ = mtm; // Keeps the main-thread proof live through all AppKit calls.

    Ok(ApplicationContract {
        class_name: actual_class.name().to_string_lossy().into_owned(),
        conforms_to_cef_app_protocol: conforms,
        handling_send_event: handling.as_bool(),
    })
}

/// Return and clear one deferred Cmd-Q/`terminate:` request. The owner must
/// close every CEF browser and shut CEF down before permitting termination.
pub fn take_quit_request() -> bool {
    TERMINATION_REQUESTED.swap(false, Ordering::SeqCst)
}

/// Install the thread-safe callback used to wake Rune when AppKit requests
/// termination or CEF schedules message-loop work.
pub fn set_mainloop_waker(waker: Option<Arc<dyn Fn() + Send + Sync>>) {
    let slot = MAINLOOP_WAKER.get_or_init(|| Mutex::new(None));
    *slot.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = waker;
}

/// Returns one queued command translated from a native Cmd-key event.
pub fn take_application_command() -> Option<ApplicationCommand> {
    APPLICATION_COMMANDS
        .get_or_init(|| Mutex::new(VecDeque::new()))
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .pop_front()
}

fn queue_native_close_command() {
    eprintln!("crab-cef: native close request intercepted");
    let commands = APPLICATION_COMMANDS.get_or_init(|| Mutex::new(VecDeque::new()));
    let mut commands = commands
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    queue_close_command(&mut commands);
    drop(commands);
    wake_mainloop();
}

fn queue_menu_command(command: ApplicationCommand) {
    APPLICATION_COMMANDS
        .get_or_init(|| Mutex::new(VecDeque::new()))
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .push_back(command);
    wake_mainloop();
}

fn queue_close_command(commands: &mut VecDeque<ApplicationCommand>) {
    // Multiple close clicks before the UI loop drains its command queue are
    // one intent. A later click after the queue is drained (including after a
    // before-unload Stay decision) creates a fresh request.
    if !commands.contains(&ApplicationCommand::Quit) {
        commands.push_back(ApplicationCommand::Quit);
    }
}

/// Register the native window that owns the CEF page. Events from other
/// windows continue through normal AppKit dispatch.
pub fn set_host_window_number(window_number: Option<isize>) {
    HOST_WINDOW_NUMBER.store(window_number.unwrap_or(-1), Ordering::SeqCst);
}

pub(super) fn wake_mainloop() {
    let Some(slot) = MAINLOOP_WAKER.get() else {
        return;
    };
    let waker = slot
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .clone();
    if let Some(waker) = waker {
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| waker()));
    }
}

fn close_delegate_subclass(
    parent: &'static AnyClass,
    original: WindowShouldCloseImp,
) -> Result<&'static AnyClass, WindowCloseGuardError> {
    let identity = NEXT_CLOSE_DELEGATE_CLASS.fetch_add(1, Ordering::SeqCst);
    let name = CString::new(format!("CrabCefWindowCloseDelegate_{identity}"))
        .map_err(|_| WindowCloseGuardError::DelegateSubclassRegistrationFailed)?;
    let Some(mut builder) = ClassBuilder::new(&name, parent) else {
        return Err(WindowCloseGuardError::DelegateSubclassRegistrationFailed);
    };
    // SAFETY: The override uses NSWindowDelegate's exact BOOL(window*) ABI;
    // installation verifies the original selector encoding first.
    unsafe {
        builder.add_method(
            sel!(windowShouldClose:),
            intercepted_window_should_close as extern "C-unwind" fn(_, _, _) -> _,
        );
    }
    let class = builder.register();
    WINDOW_CLOSE_CLASS_FORWARDERS.with(|forwarders| {
        forwarders
            .borrow_mut()
            .insert(class as *const AnyClass as usize, original);
    });
    Ok(class)
}

extern "C-unwind" fn intercepted_window_should_close(
    this: &AnyObject,
    selector: Sel,
    window: Option<&AnyObject>,
) -> Bool {
    let delegate_address = this as *const AnyObject as usize;
    let state = WINDOW_CLOSE_GUARDS.with(|guards| guards.borrow().get(&delegate_address).cloned());
    if let Some(state) = state {
        return route_window_close_request(
            state.target_window,
            window.map(|window| window as *const AnyObject as usize),
            queue_native_close_command,
            || unsafe { (state.original_window_should_close)(this, selector, window) },
        );
    }

    forward_to_original_window_should_close(this, selector, window)
}

fn forward_to_original_window_should_close(
    this: &AnyObject,
    selector: Sel,
    window: Option<&AnyObject>,
) -> Bool {
    let mut class = Some(this.class());
    while let Some(current) = class {
        let implementation = WINDOW_CLOSE_CLASS_FORWARDERS.with(|forwarders| {
            forwarders
                .borrow()
                .get(&(current as *const AnyClass as usize))
                .copied()
        });
        if let Some(original) = implementation {
            return unsafe { original(this, selector, window) };
        }
        class = current.superclass();
    }
    Bool::NO
}

fn route_window_close_request(
    target_window: usize,
    requested_window: Option<usize>,
    intercept: impl FnOnce(),
    forward: impl FnOnce() -> Bool,
) -> Bool {
    if requested_window == Some(target_window) {
        intercept();
        Bool::NO
    } else {
        forward()
    }
}

/// Forward termination to AppKit after CEF has reported all browsers closed
/// and `cef_shutdown` has completed.
pub fn permit_termination() -> Result<(), ApplicationInstallError> {
    let mtm = MainThreadMarker::new().ok_or(ApplicationInstallError::NotMainThread)?;
    let application = NSApplication::sharedApplication(mtm);
    ALLOW_TERMINATION.store(true, Ordering::SeqCst);
    let _: () = unsafe { msg_send![&*application, terminate: std::ptr::null_mut::<AnyObject>()] };
    Ok(())
}

fn register_cef_protocols() -> Result<&'static AnyProtocol, ApplicationInstallError> {
    let base = register_protocol(
        CR_APP_PROTOCOL_NAME,
        None,
        Some((sel!(isHandlingSendEvent), false)),
    )?;
    let control = register_protocol(
        CR_APP_CONTROL_PROTOCOL_NAME,
        Some(base),
        Some((sel!(setHandlingSendEvent:), true)),
    )?;
    let cef = register_protocol(CEF_APP_PROTOCOL_NAME, Some(control), None)?;
    if !control.conforms_to(base) {
        return Err(ApplicationInstallError::ProtocolHierarchyMismatch(
            "CrAppControlProtocol",
        ));
    }
    if !cef.conforms_to(control) {
        return Err(ApplicationInstallError::ProtocolHierarchyMismatch(
            "CefAppProtocol",
        ));
    }
    Ok(cef)
}

fn register_protocol(
    name: &'static CStr,
    parent: Option<&AnyProtocol>,
    method: Option<(Sel, bool)>,
) -> Result<&'static AnyProtocol, ApplicationInstallError> {
    if let Some(existing) = AnyProtocol::get(name) {
        if let Some(parent) = parent {
            if !existing.conforms_to(parent) {
                return Err(ApplicationInstallError::ProtocolHierarchyMismatch(
                    name.to_str().expect("static protocol name is UTF-8"),
                ));
            }
        }
        return Ok(existing);
    }

    let Some(mut builder) = ProtocolBuilder::new(name) else {
        return Err(ApplicationInstallError::ProtocolRegistrationFailed(
            name.to_str().expect("static protocol name is UTF-8"),
        ));
    };
    if let Some(parent) = parent {
        builder.add_protocol(parent);
    }
    if let Some((selector, takes_bool)) = method {
        if takes_bool {
            builder.add_method_description::<(objc2::runtime::Bool,), ()>(selector, true);
        } else {
            builder.add_method_description::<(), objc2::runtime::Bool>(selector, true);
        }
    }
    Ok(builder.register())
}

fn application_class(
    cef_protocol: &'static AnyProtocol,
) -> Result<&'static AnyClass, ApplicationInstallError> {
    if let Some(class) = AnyClass::get(APPLICATION_CLASS_NAME) {
        validate_class(class, cef_protocol)?;
        return Ok(class);
    }

    let Some(mut builder) = ClassBuilder::new(APPLICATION_CLASS_NAME, NSApplication::class())
    else {
        return Err(ApplicationInstallError::ClassRegistrationFailed);
    };
    let _ = builder.add_protocol(cef_protocol);

    // SAFETY: Each callback uses Objective-C's exact selector ABI. The class
    // has NSApplication as its direct superclass and is registered once.
    unsafe {
        builder.add_method(
            sel!(isHandlingSendEvent),
            is_handling_send_event as extern "C" fn(_, _) -> _,
        );
        builder.add_method(
            sel!(setHandlingSendEvent:),
            set_handling_send_event as extern "C" fn(_, _, _),
        );
        builder.add_method(sel!(sendEvent:), send_event as extern "C" fn(_, _, _));
        builder.add_method(sel!(terminate:), terminate as extern "C" fn(_, _, _));
    }

    let class = builder.register();
    validate_class(class, cef_protocol)?;
    Ok(class)
}

fn validate_class(
    class: &'static AnyClass,
    cef_protocol: &'static AnyProtocol,
) -> Result<(), ApplicationInstallError> {
    if !class
        .superclass()
        .is_some_and(|superclass| std::ptr::eq(superclass, NSApplication::class()))
    {
        return Err(ApplicationInstallError::ClassSuperclassMismatch);
    }
    verify_class_methods(class)?;
    if !class.conforms_to(cef_protocol) {
        return Err(ApplicationInstallError::ApplicationDoesNotConformToCefProtocol);
    }
    Ok(())
}

fn is_class_or_subclass(actual: &'static AnyClass, expected: &'static AnyClass) -> bool {
    let mut current = Some(actual);
    while let Some(class) = current {
        if std::ptr::eq(class, expected) {
            return true;
        }
        current = class.superclass();
    }
    false
}

fn class_hierarchy_conforms_to(class: &'static AnyClass, protocol: &'static AnyProtocol) -> bool {
    let mut current = Some(class);
    while let Some(class) = current {
        if class.conforms_to(protocol) {
            return true;
        }
        current = class.superclass();
    }
    false
}

fn verify_class_methods(class: &'static AnyClass) -> Result<(), ApplicationInstallError> {
    if class
        .verify_sel::<(), Bool>(sel!(isHandlingSendEvent))
        .is_err()
    {
        return Err(ApplicationInstallError::ClassMethodMismatch(
            "isHandlingSendEvent",
        ));
    }
    if class
        .verify_sel::<(Bool,), ()>(sel!(setHandlingSendEvent:))
        .is_err()
    {
        return Err(ApplicationInstallError::ClassMethodMismatch(
            "setHandlingSendEvent:",
        ));
    }
    if class
        .verify_sel::<(&AnyObject,), ()>(sel!(sendEvent:))
        .is_err()
    {
        return Err(ApplicationInstallError::ClassMethodMismatch("sendEvent:"));
    }
    if class
        .verify_sel::<(*mut AnyObject,), ()>(sel!(terminate:))
        .is_err()
    {
        return Err(ApplicationInstallError::ClassMethodMismatch("terminate:"));
    }
    Ok(())
}

extern "C" fn is_handling_send_event(_this: &AnyObject, _cmd: Sel) -> Bool {
    objc2::runtime::Bool::new(HANDLING_SEND_EVENT.load(Ordering::SeqCst))
}

extern "C" fn set_handling_send_event(_this: &AnyObject, _cmd: Sel, value: Bool) {
    HANDLING_SEND_EVENT.store(value.as_bool(), Ordering::SeqCst);
}

extern "C" fn send_event(this: &AnyObject, _cmd: Sel, event: &AnyObject) {
    let previous = HANDLING_SEND_EVENT.swap(true, Ordering::SeqCst);
    if let Some(command) = native_command_for_event(event) {
        APPLICATION_COMMANDS
            .get_or_init(|| Mutex::new(VecDeque::new()))
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .push_back(command);
        wake_mainloop();
        HANDLING_SEND_EVENT.store(previous, Ordering::SeqCst);
        return;
    }
    // Winit may wrap this IMP to dispatch device events; its saved IMP calls
    // here, and this superclass dispatch preserves NSApplication behavior.
    let _: () = unsafe { msg_send![super(this, NSApplication::class()), sendEvent: event] };
    HANDLING_SEND_EVENT.store(previous, Ordering::SeqCst);
}

fn native_command_for_event(event: &AnyObject) -> Option<ApplicationCommand> {
    let event = event.downcast_ref::<NSEvent>()?;
    if event.r#type() != NSEventType::KeyDown {
        return None;
    }
    let registered_window = HOST_WINDOW_NUMBER.load(Ordering::SeqCst);
    if registered_window < 0 {
        return None;
    }
    let window_number = event.windowNumber();
    let modifiers = event.modifierFlags();
    if window_number != registered_window
        || !modifiers.contains(NSEventModifierFlags::Command)
        || modifiers.intersects(NSEventModifierFlags::Option | NSEventModifierFlags::Control)
    {
        return None;
    }
    Some(match event.keyCode() {
        37 => ApplicationCommand::FocusLocation, // L
        3 => ApplicationCommand::FocusFind,      // F
        17 => ApplicationCommand::NewTab,
        13 => ApplicationCommand::CloseTab,
        15 => ApplicationCommand::Reload,
        12 => ApplicationCommand::Quit,
        _ => return None,
    })
}

#[cfg(test)]
fn command_for_key_event(
    event_type: isize,
    window_number: isize,
    modifiers: usize,
    key_code: u16,
    registered_window: isize,
    key_down: isize,
    command_mask: usize,
    excluded_masks: usize,
) -> Option<ApplicationCommand> {
    if registered_window < 0
        || event_type != key_down
        || window_number != registered_window
        || modifiers & command_mask == 0
        || modifiers & excluded_masks != 0
    {
        return None;
    }
    match key_code {
        37 => Some(ApplicationCommand::FocusLocation), // L
        3 => Some(ApplicationCommand::FocusFind),      // F
        17 => Some(ApplicationCommand::NewTab),
        13 => Some(ApplicationCommand::CloseTab),
        15 => Some(ApplicationCommand::Reload),
        12 => Some(ApplicationCommand::Quit),
        _ => None,
    }
}

extern "C" fn terminate(this: &AnyObject, _cmd: Sel, sender: *mut AnyObject) {
    if ALLOW_TERMINATION.swap(false, Ordering::SeqCst) {
        // SAFETY: this IMP is installed on an NSApplication subclass and the
        // superclass selector has the verified `terminate:` object ABI.
        let _: () = unsafe { msg_send![super(this, NSApplication::class()), terminate: sender] };
    } else {
        TERMINATION_REQUESTED.store(true, Ordering::SeqCst);
        wake_mainloop();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use objc2_foundation::{NSObject, NSPoint};

    static FORWARDED_CLOSES: AtomicIsize = AtomicIsize::new(0);

    extern "C-unwind" fn synthetic_window_should_close(
        _this: &AnyObject,
        _selector: Sel,
        _window: Option<&AnyObject>,
    ) -> Bool {
        FORWARDED_CLOSES.fetch_add(1, Ordering::SeqCst);
        Bool::YES
    }

    #[test]
    fn profile_menu_actions_queue_the_app_command() {
        queue_menu_command(ApplicationCommand::ChangeProfile);
        assert_eq!(
            take_application_command(),
            Some(ApplicationCommand::ChangeProfile)
        );
        queue_menu_command(ApplicationCommand::NewProfile);
        assert_eq!(
            take_application_command(),
            Some(ApplicationCommand::NewProfile)
        );
    }

    #[test]
    fn installation_is_rejected_off_main_thread_before_appkit_registration() {
        let result = std::thread::spawn(install_cef_application)
            .join()
            .expect("guard must not panic");
        assert_eq!(result, Err(ApplicationInstallError::NotMainThread));
    }

    #[test]
    fn accepts_descendant_runtime_class_and_rejects_unrelated_class() {
        let protocol = ProtocolBuilder::new(c"CrabCefTestPrivateProtocol")
            .expect("test protocol name is unused")
            .register();
        let mut base = ClassBuilder::new(c"CrabCefTestRuntimeBase", NSObject::class())
            .expect("test base class name is unused");
        assert!(base.add_protocol(protocol));
        let base = base.register();
        let descendant = ClassBuilder::new(c"NSKVONotifying_CrabCefTestRuntimeBase", base)
            .expect("test descendant class name is unused")
            .register();
        let unrelated = ClassBuilder::new(c"CrabCefTestUnrelated", NSObject::class())
            .expect("test unrelated class name is unused")
            .register();

        assert!(is_class_or_subclass(descendant, base));
        assert!(!is_class_or_subclass(unrelated, base));
        assert!(!is_class_or_subclass(NSObject::class(), base));
        assert!(!descendant.conforms_to(protocol));
        assert!(class_hierarchy_conforms_to(descendant, protocol));
        assert!(!class_hierarchy_conforms_to(unrelated, protocol));
    }

    #[test]
    fn native_shortcuts_are_limited_to_host_window_and_plain_command_modifiers() {
        let key_down = 10;
        let command = 1 << 20;
        let option = 1 << 19;
        let control = 1 << 18;
        assert_eq!(
            command_for_key_event(
                key_down,
                42,
                command,
                37,
                42,
                key_down,
                command,
                option | control
            ),
            Some(ApplicationCommand::FocusLocation)
        );
        assert_eq!(
            command_for_key_event(
                key_down,
                7,
                command,
                17,
                42,
                key_down,
                command,
                option | control
            ),
            None
        );
        assert_eq!(
            command_for_key_event(
                key_down,
                42,
                command | option,
                17,
                42,
                key_down,
                command,
                option | control
            ),
            None
        );
        assert_eq!(
            command_for_key_event(
                key_down,
                42,
                command | control,
                13,
                42,
                key_down,
                command,
                option | control
            ),
            None
        );
        assert_eq!(
            command_for_key_event(
                key_down,
                42,
                command,
                12,
                42,
                key_down,
                command,
                option | control
            ),
            Some(ApplicationCommand::Quit)
        );
        assert_eq!(
            command_for_key_event(1, 42, command, 12, 42, key_down, command, option | control),
            None
        );
    }

    #[test]
    fn native_nonkeyboard_events_are_ignored_before_reading_keycode() {
        let nonkeyboard_event = NSEvent::otherEventWithType_location_modifierFlags_timestamp_windowNumber_context_subtype_data1_data2(
            NSEventType::ApplicationDefined,
            NSPoint::new(0.0, 0.0),
            NSEventModifierFlags::empty(),
            0.0,
            42,
            None,
            0,
            0,
            0,
        )
        .expect("AppKit should construct a synthetic NSEvent");

        set_host_window_number(Some(42));
        assert_eq!(native_command_for_event(&nonkeyboard_event), None);

        let chars = objc2_foundation::NSString::from_str("l");
        let key_event = NSEvent::keyEventWithType_location_modifierFlags_timestamp_windowNumber_context_characters_charactersIgnoringModifiers_isARepeat_keyCode(
            NSEventType::KeyDown,
            NSPoint::new(0.0, 0.0),
            NSEventModifierFlags::Command,
            0.0,
            42,
            None,
            &chars,
            &chars,
            false,
            37,
        )
        .expect("AppKit should construct a synthetic key event");
        assert_eq!(
            native_command_for_event(&key_event),
            Some(ApplicationCommand::FocusLocation)
        );
        set_host_window_number(None);
    }

    #[test]
    fn close_delegate_subclass_intercepts_only_its_window_and_restores_class() {
        let class_name = CString::new(format!(
            "CrabCefTestCloseDelegate_{}",
            NEXT_CLOSE_DELEGATE_CLASS.fetch_add(1, Ordering::SeqCst)
        ))
        .unwrap();
        let mut base_builder = ClassBuilder::new(&class_name, NSObject::class()).unwrap();
        unsafe {
            base_builder.add_method(
                sel!(windowShouldClose:),
                synthetic_window_should_close as extern "C-unwind" fn(_, _, _) -> _,
            );
        }
        let base = base_builder.register();
        assert!(base
            .verify_sel::<(Option<&AnyObject>,), Bool>(sel!(windowShouldClose:))
            .is_ok());
        let delegate: Retained<NSObject> = unsafe { msg_send![base, new] };
        let unrelated_window: Retained<NSObject> = unsafe { msg_send![NSObject::class(), new] };
        let delegate_address = Retained::as_ptr(&delegate) as usize;
        let target_window = delegate_address;
        let original: WindowShouldCloseImp = unsafe {
            std::mem::transmute(
                base.instance_method(sel!(windowShouldClose:))
                    .unwrap()
                    .implementation(),
            )
        };
        let intercepted = close_delegate_subclass(base, original).unwrap();
        WINDOW_CLOSE_GUARDS.with(|guards| {
            guards.borrow_mut().insert(
                delegate_address,
                Rc::new(WindowCloseState {
                    target_window,
                    original_window_should_close: original,
                }),
            );
        });

        let previous = unsafe {
            object_setClass(
                Retained::as_ptr(&delegate).cast_mut().cast::<AnyObject>(),
                intercepted,
            )
        };
        assert_eq!(previous, base as *const AnyClass);
        let _ = APPLICATION_COMMANDS
            .get_or_init(|| Mutex::new(VecDeque::new()))
            .lock()
            .unwrap()
            .drain(..)
            .count();
        FORWARDED_CLOSES.store(0, Ordering::SeqCst);

        let target_result: Bool =
            unsafe { msg_send![&*delegate, windowShouldClose: &*delegate as &AnyObject] };
        assert!(!target_result.as_bool());
        assert_eq!(FORWARDED_CLOSES.load(Ordering::SeqCst), 0);
        assert_eq!(
            APPLICATION_COMMANDS
                .get()
                .unwrap()
                .lock()
                .unwrap()
                .pop_front(),
            Some(ApplicationCommand::Quit)
        );

        let forwarded_result: Bool =
            unsafe { msg_send![&*delegate, windowShouldClose: &*unrelated_window as &AnyObject] };
        assert!(forwarded_result.as_bool());
        assert_eq!(FORWARDED_CLOSES.load(Ordering::SeqCst), 1);

        let later_class_name = CString::new(format!(
            "CrabCefTestCloseDelegateObserver_{}",
            NEXT_CLOSE_DELEGATE_CLASS.fetch_add(1, Ordering::SeqCst)
        ))
        .unwrap();
        let later_class = ClassBuilder::new(&later_class_name, intercepted)
            .unwrap()
            .register();
        let previous = unsafe {
            object_setClass(
                Retained::as_ptr(&delegate).cast_mut().cast::<AnyObject>(),
                later_class,
            )
        };
        assert_eq!(previous, intercepted as *const AnyClass);
        WINDOW_CLOSE_GUARDS.with(|guards| {
            guards.borrow_mut().remove(&delegate_address);
        });
        let later_subclass_result: Bool =
            unsafe { msg_send![&*delegate, windowShouldClose: &*unrelated_window as &AnyObject] };
        assert!(later_subclass_result.as_bool());
        assert_eq!(FORWARDED_CLOSES.load(Ordering::SeqCst), 2);

        let restored = unsafe {
            object_setClass(
                Retained::as_ptr(&delegate).cast_mut().cast::<AnyObject>(),
                base,
            )
        };
        assert_eq!(restored, later_class as *const AnyClass);
        assert!(std::ptr::eq(delegate.class(), base));
    }

    #[test]
    fn native_close_commands_coalesce_until_drained_then_allow_retry() {
        let mut commands = VecDeque::from([ApplicationCommand::NewTab]);
        queue_close_command(&mut commands);
        queue_close_command(&mut commands);
        assert_eq!(
            commands,
            VecDeque::from([ApplicationCommand::NewTab, ApplicationCommand::Quit])
        );
        assert_eq!(commands.pop_front(), Some(ApplicationCommand::NewTab));
        assert_eq!(commands.pop_front(), Some(ApplicationCommand::Quit));
        queue_close_command(&mut commands);
        assert_eq!(commands, VecDeque::from([ApplicationCommand::Quit]));
    }
}
