//! The first portable Rust-owned workspace state slice.
//!
//! It decodes the current v7 envelope, keeps modeled topology typed, preserves
//! unported fields, and implements in-memory browsing transitions and address
//! resolution. It does not read/write files or claim v1-v6 migration support.

mod bookmarks;
mod document;
mod downloads;
mod history;
mod model;
mod omnibox;
mod pane;
mod profile;
mod settings;
mod store;

pub use bookmarks::{
    Bookmark, BookmarkError, BookmarkStoreError, Bookmarks, BookmarksFileStore,
    DEFAULT_BOOKMARK_LIMIT,
};
pub use document::{
    CloseWindowOutcome, SelectionError, StateError, TabMove, TabProjection, WorkspaceDocument,
    WORKSPACE_SCHEMA_VERSION,
};
pub use downloads::{
    Download, DownloadError, DownloadState, DownloadStoreError, Downloads, DownloadsFileStore,
    DEFAULT_DOWNLOAD_LIMIT,
};
pub use history::{
    History, HistoryEntry, HistoryError, HistoryFileStore, HistoryStoreError, DEFAULT_HISTORY_LIMIT,
};
pub use model::{
    ContentPane, EngineProfileID, ItemKind, PaneArrangement, PaneID, PaneWidthMode, SidebarItem,
    SidebarItemContent, SidebarItemID, Space, SpaceID, SpaceTheme, Window, WindowID, WindowMode,
    Workspace,
};
pub use omnibox::{resolve_address, AddressKind, ResolvedAddress};
pub use pane::{
    PaneDropPosition, PaneFrame, PaneGeometry, PaneLayout, PaneSplitGeometry, DIVIDER_THICKNESS,
    MAXIMUM_DEPTH, MAXIMUM_NODES, MINIMUM_PANE_LENGTH,
};
pub use profile::{Profile, ProfileError, MAX_PROFILE_NAME_LEN};
pub use settings::{Settings, SettingsError, SettingsFileStore};
pub use store::{LoadOutcome, StoreError, WorkspaceFileStore};
