import EngineBridge
import Foundation

/// Placeholder for the agent surface (M4/M5 in `ROADMAP.md`).
///
/// Nothing depends on this target, which is the point (`AGENT-SURFACE.md` §9): it can be
/// compiled out, and shipping it behind a flag is therefore honest rather than aspirational.
/// M4 lands the stdio MCP server and read-only tools; M5 lands loopback HTTP, token auth, and
/// the L0 authorization boundary.
public enum AgentSurface {
    public static let milestone = "M4/M5 — agent surface"
}
