import AppKit
import SwiftUI

/// A SwiftUI view in a real `NSWindow`, openable from anywhere.
///
/// Both of this app's windows are held this way rather than declared as SwiftUI
/// `Window` scenes, and the reason is the same for each: they have to be
/// openable from `AppDelegate` and from a `MenuBarExtra` menu, neither of which
/// has a view hierarchy to read `openWindow` out of. The main window needs it
/// for `applicationShouldHandleReopen`, which is what a click on the Dock icon
/// becomes; the Settings window needs it because SwiftUI's `Settings` scene
/// opens via `showSettingsWindow:`, routed through an app menu an `LSUIElement`
/// app does not have.
///
/// This file previously carried a note saying cupertino's `OpeningResizeGuard`
/// was deliberately not copied, because "a workaround without its symptom is
/// just unexplained code" — the windows here were plain stacks and did not
/// resize themselves. `MainView` is a `NavigationSplitView` now, which is the
/// symptom arriving. The guard and the degenerate-frame check come with it, and
/// both are load-bearing rather than defensive: the comments below record what
/// each one was measured preventing.
@MainActor
final class HostedWindow {
  private let title: String
  private let autosaveName: String
  private let contentSize: NSSize?
  private let content: () -> AnyView

  /// Not released on close, so reopening restores the same window and AppKit
  /// keeps the frame it autosaved.
  private var window: NSWindow?

  /// Lives only long enough to see off SwiftUI's opening resize. See `show()`.
  private var resizeGuard: OpeningResizeGuard?

  /// Writes the frame back out, in place of the autosave that used to. See
  /// `FrameSaver`.
  private var frameSaver: FrameSaver?

  /// `contentSize` is the size the window opens at the very first time, before
  /// there is an autosaved frame to restore. A window that gives none takes
  /// SwiftUI's own fitting size instead, floored by the content's
  /// `minWidth`/`minHeight` — which is right for the main window and wrong for
  /// a grouped `Form`, whose fitting width is whatever the longest footer
  /// sentence would like.
  init(
    title: String, autosaveName: String, contentSize: NSSize? = nil,
    content: @escaping () -> some View
  ) {
    self.title = title
    self.autosaveName = autosaveName
    self.contentSize = contentSize
    self.content = { AnyView(content()) }
  }

  /// The floor under which a restored frame is corrupt rather than merely
  /// small. `contentMinSize` is the real answer wherever AppKit has one — an
  /// `NSHostingController` propagates the content's `minWidth`/`minHeight` into
  /// it — but it is zero for content that declares no minimum, and zero accepts
  /// the 1x32 frame this exists to reject. Small enough that no window anyone
  /// dragged by hand lands under it.
  private static let degenerateContentSize = NSSize(width: 200, height: 150)

  /// Whether `window` is currently sized to hold its own content.
  ///
  /// The tolerance is for the equality case, which is the common one and must
  /// not trip: AppKit clamps a drag at `contentMinSize`, autosaves exactly that,
  /// and restores it back. Rejecting a frame the user themselves resized to the
  /// minimum would trade a crash for a window that forgets its size.
  fileprivate static func canHoldContent(_ window: NSWindow) -> Bool {
    let content = window.contentRect(forFrameRect: window.frame).size
    let minimum = window.contentMinSize
    let required = NSSize(
      width: max(minimum.width, degenerateContentSize.width),
      height: max(minimum.height, degenerateContentSize.height))
    return content.width >= required.width - 1 && content.height >= required.height - 1
  }

  /// Whether `other` is this window, for a view that has to know its own closed:
  /// the content outlives a close, so `onDisappear` is not that moment.
  func owns(_ other: Any?) -> Bool {
    guard let window else { return false }
    return other as? NSWindow === window
  }

  func show() {
    if window == nil {
      let hosting = NSHostingController(rootView: content())
      // The minimum and nothing else: for a window that names its own size,
      // SwiftUI's preferred size is not wanted, but the content's minimums
      // still have to become the resize floor. A window naming no size wants
      // the preferred size, so it must not be suppressed there.
      if contentSize != nil {
        hosting.sizingOptions = [.minSize]
      }

      let created = NSWindow(contentViewController: hosting)
      created.title = title
      created.styleMask = [.titled, .closable, .miniaturizable, .resizable]
      created.isReleasedWhenClosed = false
      // Neither of this app's two windows is a document, and macOS tabs any two
      // same-class titled, resizable windows when the user has set Desktop &
      // Dock → "Prefer tabs when opening documents" to Always. `.automatic` is
      // the NSWindow default, so without this the Settings window is absorbed as
      // a TAB of the main window on those Macs — with one titlebar, one tab
      // strip, and ⌘, appearing to do nothing because the pane it opened is
      // behind the tab you were already looking at.
      //
      // Set here rather than per window because it is true of both: this app has
      // exactly one main window and one Settings window, and neither has a
      // second instance to be tabbed WITH in the first place.
      created.tabbingMode = .disallowed

      // SwiftUI's own fitting size, read before a remembered frame overwrites
      // it. It is the fallback for a remembered frame that turns out to be
      // unusable, and for a window naming no `contentSize` it is the only one
      // there is.
      let natural = created.frame
      // `setFrameUsingName`, and never `setFrameAutosaveName`. The two read the
      // same key in the same format — a frame saved by a build that used the
      // autosave still restores here — but naming a window for autosave also
      // makes AppKit write the frame out from inside `-[NSWindow
      // _setFrameCommon:]`, and that write aborts a SwiftUI app. Diagnosed in
      // armada from a 2026-09-18 crash report: SwiftUI resizes the window during
      // the window's own layout pass (`NSHostingView.windowDidLayout`), the
      // autosave persists the new frame, persisting posts
      // `NSUserDefaultsDidChange`, SwiftUI's `@AppStorage` observer reads that as
      // a settings change and dirties the hosting view, and the
      // `setNeedsUpdateConstraints` that follows lands inside the layout pass
      // that is still running. AppKit throws rather than re-enter, nobody catches
      // it, and the process takes SIGABRT. It needs no bad frame and no bad
      // window: one `@AppStorage` anywhere in the app is fuel enough, and this
      // app has plenty.
      //
      // The answer is not to stop persisting but to persist outside a layout
      // pass, which is `FrameSaver` below. The return value is the question that
      // used to be asked of `UserDefaults` directly: has anybody ever sized this
      // window themselves?
      //
      // `!DemoSeed.isEnabled` short-circuits the restore as well as answering the
      // question: a remembered frame is the developer's, and a capture must not
      // inherit whatever size they last dragged this window to.
      let remembered = !DemoSeed.isEnabled && created.setFrameUsingName(autosaveName)

      // A remembered frame wins — but only if the content can live in it.
      // AppKit restores whatever was last written under that key, including a
      // frame no layout can satisfy, and a SwiftUI `NavigationSplitView` handed
      // one of those does not merely look wrong: it fails to converge. The
      // split item's edge insets and the hosting view's safe-area insets
      // invalidate each other, and past 193 constraint passes in one display
      // cycle AppKit throws an exception nobody catches. Measured in cupertino
      // with a saved frame of 1x32 — the app died 1.4s into launch, before a
      // window had ever been on screen.
      //
      // Self-perpetuating, which is what earns a guard rather than a one-time
      // reset of the key: `OpeningResizeGuard` below pins the window at whatever
      // it opened with, and the autosave writes that straight back out. One bad
      // frame poisons every launch that follows it.
      let unusable = remembered && !Self.canHoldContent(created)
      if unusable { created.setFrame(natural, display: false) }

      // After the restore, never before. Restoring resizes the window — to the
      // remembered frame when there is one, and to SwiftUI's own idea of the
      // content's width when there is not.
      if !remembered || unusable || DemoSeed.isEnabled, let contentSize {
        created.setContentSize(contentSize)
      }
      created.center()

      // Overwrite the frame that was just rejected. `FrameSaver` writes on a
      // user resize, and nothing done here is one, so without this the bad
      // value sits in prefs forever — rediscovered and discarded on every
      // launch, and taking the window's remembered position down with it.
      if unusable { created.saveFrame(usingName: autosaveName) }
      window = created
      // Never under screenshot mode, and this is the other half of the guard on
      // `remembered` rather than a repeat of it. That one stops a capture
      // INHERITING the developer's window size; this stops it WRITING ITS OWN
      // back out, under the very same key the real window reads — the autosave
      // this replaces did exactly that, so a `make screenshots` run would
      // quietly resize the developer's windows to the pinned capture sizes and
      // leave them that way. Measured in cupertino, where
      // `NSWindow Frame settings-panes` was found holding exactly
      // `settingsContentSize` plus a titlebar.
      //
      // A capture has nothing to remember anyway: it opens one window, shoots it
      // and exits.
      if !DemoSeed.isEnabled {
        frameSaver = FrameSaver(window: created, name: autosaveName)
      }

      // SwiftUI sizes a `NavigationSplitView` window to its own idea of the
      // content's width on a layout pass that lands after `show()` has already
      // returned. Nothing set beforehand survives it: not `setContentSize`, not
      // `sizingOptions`, not an `idealWidth` on the content, and not a frame
      // restored from the autosave — which is the part that matters, because
      // without this a window the user had resized came back the wrong size.
      resizeGuard = OpeningResizeGuard(window: created, intended: created.frame)
    }

    // `makeKeyAndOrderFront` does not restore a miniaturized window — it orders
    // the Dock tile front and leaves the window in the Dock, so the menu item
    // looks like a button that does nothing. The window is reused rather than
    // rebuilt, so this is a state it will genuinely be found in.
    if window?.isMiniaturized == true { window?.deminiaturize(nil) }
    window?.makeKeyAndOrderFront(nil)

    // Then the app itself, every time and not only on the first open. Ordering
    // a window front is order *within* an app; it says nothing about which app
    // the user is looking at, so an accessory app that skips this leaves its
    // window behind whatever was in front.
    //
    // `activate(ignoringOtherApps:)`, not the cooperative `activate()`. The
    // cooperative call asks the frontmost app to yield the foreground and is
    // refused when nobody yields — which is every time the request arrives from
    // a menu bar extra, because the user is in some other app and that app was
    // never asked. It is why "Open Bastion" on a window that was already open
    // looked like it did nothing: the first open only appeared to work because
    // `DockPresence.update()` fires the forceful call on the .accessory →
    // .regular transition, and every open after that early-returns straight
    // past it with the policy already .regular.
    //
    // Except under `appshot capture`, which launches with `open -g` on purpose
    // and activates for the moment of each shot. An app calling this at launch
    // is then fighting the driver for the foreground, and the symptom is one
    // shot in a run dying with "would not come to the front", on no particular
    // screen, passing on the next attempt. Ordering our *own* windows front,
    // above, is still fine — that is order within the app, not which app is
    // active.
    //
    // Note the skill's advice runs the other way: it says a staged app on
    // macOS 14+ MUST self-activate or every shot fails. Cupertino suppresses
    // both this and `DockPresence`'s call and its captures work, and the reason
    // is probably that `DockPresence` still flips the activation policy to
    // `.regular` under demo — which for an `LSUIElement` app is itself a
    // foreground transition. Bastion is the same shape, so it does the same
    // thing. If a run ever dies with "would not come to the front", the fix is
    // a self-activation in `MainView`'s `.task`, and this comment is the note
    // saying that was considered rather than missed.
    if !DemoSeed.isEnabled {
      NSApp.activate(ignoringOtherApps: true)
    }

    // Last, and after the window is actually on screen: `DockPresence` counts
    // visible windows, and a window ordered front after the count is a Dock
    // icon that does not appear until the next window event.
    DockPresence.update()
  }
}

/// Holds a window at the size it was opened at, for as long as it takes SwiftUI
/// to stop arguing — and not one moment longer.
///
/// SwiftUI resizes a hosted `NavigationSplitView` window unprompted, a layout
/// pass or two after it is ordered front. Every resize after that is a person
/// dragging a corner, and undoing one of those is the bug this must not become,
/// so the whole thing expires on a deadline.
@MainActor
private final class OpeningResizeGuard {
  /// How long SwiftUI gets to argue. Three quarters of a second is long enough
  /// for a window that has only just appeared and far too short for anyone to
  /// have grabbed its edge. `FrameSaver` waits the same span out before it
  /// starts believing what it sees.
  static let settle = Duration.milliseconds(750)

  private var token: NSObjectProtocol?

  init?(window: NSWindow, intended: NSRect) {
    // Refusing here is what stops a bad frame becoming permanent: this observer
    // is what would hold the window at it long enough for the autosave to write
    // it back out. Nothing to see off is better than a size nothing can satisfy.
    guard HostedWindow.canHoldContent(window) else { return nil }
    token = NotificationCenter.default.addObserver(
      forName: NSWindow.didResizeNotification, object: window, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        window.setFrame(intended, display: false)
      }
    }
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.settle)
      self?.stop()
    }
  }

  func stop() {
    guard let token else { return }
    NotificationCenter.default.removeObserver(token)
    self.token = nil
  }
}

/// Remembers where the person put a window, in place of AppKit's frame autosave.
///
/// Two differences from `setFrameAutosaveName`, and each is the whole reason
/// this exists.
///
/// **It writes on a turn of its own.** The autosave writes from inside the
/// `setFrame` that prompted it, which on a SwiftUI-driven resize means writing
/// to `UserDefaults` in the middle of the window's layout pass — the abort
/// described in `HostedWindow.show()`. Every write here is one main-actor hop
/// removed from whatever caused it, so the `@AppStorage` invalidation it sets
/// off arrives at a window that has finished laying out.
///
/// **It only believes the person.** `didEndLiveResize` and `didMove` are
/// somebody dragging an edge or a title bar; `didResize` is also every size
/// SwiftUI tries on its own, which is the value `contentSize` exists to
/// overrule. Listening starts once `OpeningResizeGuard` has stopped pushing the
/// frame around, for the same reason.
@MainActor
private final class FrameSaver {
  private let window: NSWindow
  private let name: String
  private var tokens: [NSObjectProtocol] = []
  private var pending = false

  init(window: NSWindow, name: String) {
    self.window = window
    self.name = name
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: OpeningResizeGuard.settle)
      self?.listen()
    }
  }

  private func listen() {
    for notification in [NSWindow.didEndLiveResizeNotification, NSWindow.didMoveNotification] {
      tokens.append(
        NotificationCenter.default.addObserver(
          forName: notification, object: window, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.schedule() }
        })
    }
  }

  /// One write per turn, however many notifications land in it: a drag that
  /// both resizes and moves the window posts two, and they describe the same
  /// frame.
  private func schedule() {
    guard !pending else { return }
    pending = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      pending = false
      // The same floor the restore applies, on the way out rather than on the
      // way in. A frame no layout can satisfy is not worth keeping, and keeping
      // one is what makes it permanent — see `show()`.
      guard window.isVisible, HostedWindow.canHoldContent(window) else { return }
      window.saveFrame(usingName: name)
    }
  }
}
