//! Husk: a small shell for desktop apps drawn entirely in Zig. It owns the window, the
//! keyboard and mouse, and the pixels. There is no web view anywhere.
//!
//! macOS has a version of its own. Windows and Linux share one, with a thin layer below it.
const builtin = @import("builtin");
const options = @import("options");
/// Built to be driven by a test.
pub const testing = options.testing;
pub const canvas = @import("canvas.zig");
pub const ui = @import("ui.zig");
pub const capture = @import("capture.zig");
pub const camera = @import("camera.zig");
pub const playback = @import("playback.zig");
pub const secrets = @import("secrets.zig");
pub const owner = @import("owner.zig");
pub const held = @import("held.zig");
const taken = @import("taken.zig");
pub const Image = taken.Image;
pub const Taken = taken.Taken;
const system = if (builtin.os.tag == .macos and !options.portable) @import("mac.zig") else @import("desk.zig");

pub const Options = struct {
    title: []const u8,
    width: f64 = 1200,
    height: f64 = 780,
    min_width: f64 = 760,
    min_height: f64 = 480,
    /// Describes everything on screen. Runs on the main thread.
    draw: *const fn (*ui.Ui) void,
    /// Gets files and pictures that are dropped on the window or pasted.
    take: ?*const fn (Taken) void = null,
};

pub const run = system.run;
pub const redraw = system.redraw;
pub const redrawIn = system.redrawIn;
pub const date = system.date;
pub const copy = system.copy;
pub const play = system.play;
pub const focused = system.focused;
pub const openLink = system.openLink;
pub const notify = system.notify;
pub const pickPicture = system.pickPicture;
pub const pickFile = system.pickFile;
/// Reads a picture and shrinks it to fit in a square. Null when it isn't one.
pub const readImage = system.readImage;
pub const saveFile = system.saveFile;
/// Fills the screen where the system layer can, which is Wayland for now.
pub const fullscreen = system.fullscreen;
pub const setTheme = system.setTheme;
