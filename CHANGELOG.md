# Changelog

What's new in each release of OpenTab, written for the people who use it.
Version headings and dates follow Keep a Changelog; categories are
New / Changed / Improved / Fixed / Security.

## [0.4.4] - 2026-12-24

### Improved

- Reading and choosing tabs in Chrome and other Chromium browsers is faster, most of all with several windows or many tabs in one window.
- OpenTab uses less CPU in the background: it reacts to a burst of title changes once every two seconds, and searches less often for windows on other Spaces that it could not reach. Opening the switcher still refreshes the app in front at once.

### Fixed

- The switcher could open with your windows in an old order, because an app switch was recorded only after a busy browser had finished listing its tabs. Switches are now recorded without waiting for the browser.
- A browser that was slow to answer once could lose all its tabs in the switcher for a while. They now stay unless it repeatedly fails to answer.

## [0.4.3] - 2026-12-20

### Improved

- OpenTab asks your browsers for their tabs less often while the switcher is closed, so it uses less CPU and energy in the background. A tab you open or rename in a browser window you are not using can take up to 30 seconds to show in the switcher. Tabs in the browser you are using update as before.
- OpenTab stops asking every few seconds about background apps whose windows it cannot read, and its log no longer fills with the same failure.

## [0.4.2] - 2026-12-01

### Improved

- OpenTab's background checks for window changes run on the Mac's efficiency cores, so OpenTab uses less energy while you are not switching windows. Opening the switcher and choosing a window are as fast as before.

### Fixed

- After you switch tabs in a Finder, Preview or Ghostty window, the tab you left no longer appears as a row of its own for several seconds. A window with tabs also no longer turns into a plain row for a moment while its app is busy.

## [0.4.1] - 2026-10-27

### Fixed

- A Finder, Preview or Ghostty window with tabs shows as one row with a tab count, including when it is on another desktop or in full screen. Right Arrow lists its tabs, and choosing one switches to that desktop and that tab. Each tab used to linger as a row of its own, and choosing one only brought the app forward.

### Changed

- In the tab list (Right Arrow), Enter switches to the selected tab. In the main list, Enter still starts a search.

## [0.4.0] - 2026-10-02

### New

- When OpenTab finds an update in the background, the menu bar icon shows a blue dot and the menu offers "Update Available: x.y.z…" in place of Check for Updates…. The update window used to open behind your other apps, where it was easy to miss. If you leave the update unopened for three days, its window comes forward once. With the menu bar icon hidden, the window opens as before.
- Settings › About has a "Download and install updates automatically" option, off by default. A downloaded update installs when OpenTab quits, or right away from "Restart to Update" in the menu bar menu or in About.

### Changed

- OpenTab checks for updates every six hours instead of once a day.

## [0.3.4] - 2026-10-02

### Fixed

- The menu bar menu no longer warns "Secure Input Is Blocking Shortcuts" whenever a password field has focus, and Settings no longer says shortcuts may not reach OpenTab. Secure Input never stopped OpenTab's shortcuts from working.

## [0.3.3] - 2026-09-09

### Changed

- The switcher now appears in screen recordings, screenshots and screen shares. It was previously left out of screen capture, so a recording showed everything except the switcher.

## [0.3.2] - 2026-09-08

### Changed

- OpenTab has a new app icon and a new menu bar icon.

## [0.3.1] - 2026-09-08

### Changed

- The search pill in the switcher reads "Enter to search", and the first-run guide, the shortcut fields and the README call the key Enter. The numeric keypad's key is "Keypad Enter".
- The menu bar menu no longer shows icons or Rebuild Index. About OpenTab sits with Check for Updates…, and Settings… and Quit each stand in their own group.
- Settings › General no longer has the Hidden windows list; window titles are no longer filtered by patterns you typed.
- Settings › General no longer has the Index section with its row count and Rebuild Index button; the list refreshes itself every few seconds.

### Fixed

- The number beside a row now means only the tabs behind that row. A window row shows no number, so an app with two windows no longer shows "2" on each of them.

## [0.3.0] - 2026-09-05

### New

- The first-run guide asks which shortcut you want. Choosing Command-Tab turns on "Open OpenTab at login" with it, so a crash cannot leave you without an app switcher until the next login.
- Every shortcut field has a × that puts its default back.

### Changed

- Command-Tab opens OpenTab by default, including on existing installs that never changed the shortcut; the system app switcher comes back when OpenTab quits. Option-Tab is one click away in Settings › Shortcuts, is offered at first run, and OpenTab falls back to it on its own before Accessibility is granted, while another copy of OpenTab is running, and on a Mac where Command-Tab cannot be taken over. An install where you chose Option-Tab yourself keeps it.
- The menu bar menu is a short list of actions: Open Switcher, Search Windows, Rebuild Index, Check for Updates…, About OpenTab, Settings… and Quit OpenTab. A single attention row appears at the top only when something needs fixing, and the menu bar icon carries an orange dot while it is there.
- Settings has four tabs, General, Shortcuts, Privacy and About. About holds the version, the update controls and the memory and uptime line.
- Shortcuts are written with the key's name, "⌘ Tab" rather than "⌘⇥", everywhere OpenTab shows one.

### Fixed

- The search shortcut can no longer be set to Command-Tab, which registered and never fired.
- A shortcut already used by one of OpenTab's other fields is refused when you record it.
- Turning Accessibility off while OpenTab is running gives the system Command-Tab back at once.

## [0.2.0] - 2026-09-05

### New

- OpenTab checks for a newer version once a day and offers to install it with one click; the check tells GitHub your IP address, OpenTab's name and version, and nothing about you or your windows. Turn it off under Settings › General, or check by hand with "Check for Updates…" from the menu bar icon.

## [0.1.1] - 2026-09-05

### New

- OpenTab warns you, once at launch and in Settings, when another copy of it is running: both copies answer the shortcut, so every press would open two switchers.

## [0.1.0] - 2026-09-04

**Every window and every tab in one list, on Option-Tab.**

### New

- Hold Option and tap Tab to walk through every open window; let go to switch. Option-Shift-Tab walks backwards.
- Press Return in the list, or Command-Shift-L anywhere, to search by app, window title, tab title or address.
- Search is forgiving: a few characters in the right order are enough. Chinese titles match by character, full pinyin or initials, so "wj" finds 文件.
- Windows on other Spaces and in full screen are listed and reachable like any other.
- Safari, Chrome, Edge, Brave and other Chromium browsers list their tabs alongside their windows.
- Finder, Ghostty and iTerm2 tabs are listed too, as are the tabs of other apps that use native macOS tabs.
- Right arrow opens a window's tabs in a side pane with favicons. While searching, Command-W closes the selected tab.
- Private and incognito windows stay out of the list unless you opt in under Settings › Privacy.
- Settings: panel position, text size and width, sort by recency or name, the three shortcuts, open at login, and title patterns to hide.
- Optional: let OpenTab take over the system Command-Tab. Off by default; the system switcher returns when OpenTab quits.
- On first launch OpenTab offers to move itself into Applications so the Accessibility permission you grant keeps working, then walks you through the permissions it needs.
