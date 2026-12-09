#ifndef BARK_BROWSER_HOOKS_H_
#define BARK_BROWSER_HOOKS_H_

#include <string>

class GURL;
class BrowserWindowInterface;
struct NavigateParams;
namespace content { class NavigationThrottleRegistry; }

namespace bark {
// The native sidebar registers these at startup. Chromium calls them without
// depending on the sidebar, as with pinned_tab_close.h.

// Lets a Bark window present the New Tab command before a destination exists.
using NewTabComposerHook = bool (*)(BrowserWindowInterface*);
inline NewTabComposerHook& NewTabComposer() {
  static NewTabComposerHook hook = nullptr;
  return hook;
}
inline bool ShowNewTabComposer(BrowserWindowInterface* browser) {
  return NewTabComposer() && NewTabComposer()(browser);
}

// Lets a window just opened by New Window or New Incognito Window start in
// the address composer, since its person is about to go somewhere.
using NewWindowComposerHook = void (*)();
inline NewWindowComposerHook& NewWindowComposer() {
  static NewWindowComposerHook hook = nullptr;
  return hook;
}
inline void ShowNewWindowComposer() {
  if (NewWindowComposer()) NewWindowComposer()();
}

// Presents Bark's native settings; false keeps Chromium's normal route.
using PreferencesHook = bool (*)(BrowserWindowInterface*);
inline PreferencesHook& PreferencesPresenter() {
  static PreferencesHook hook = nullptr;
  return hook;
}
inline bool ShowPreferences(BrowserWindowInterface* browser) {
  return PreferencesPresenter() && PreferencesPresenter()(browser);
}

// Adds Bark's navigation throttles, such as Peek for links in pinned tabs.
using NavigationThrottleHook = void (*)(content::NavigationThrottleRegistry&);
inline NavigationThrottleHook& NavigationThrottles() {
  static NavigationThrottleHook hook = nullptr;
  return hook;
}
inline void AddNavigationThrottles(content::NavigationThrottleRegistry& registry) {
  if (NavigationThrottles()) NavigationThrottles()(registry);
}

// Places a newly created web browsing context in Peek. A handled request
// returns the original NavigateParams with its normal navigation result.
using NewContentsPeekHook = bool (*)(NavigateParams&);
inline NewContentsPeekHook& NewContentsPeek() {
  static NewContentsPeekHook hook = nullptr;
  return hook;
}
inline bool ShowNewContentsInPeek(NavigateParams& params) {
  return NewContentsPeek() && NewContentsPeek()(params);
}

// Returns true when a Little window handled this external URL. Chromium
// retains the original startup tab and its launch metadata on fallback.
using ExternalLinkHook = bool (*)(const GURL&);
inline ExternalLinkHook& ExternalLink() {
  static ExternalLinkHook hook = nullptr;
  return hook;
}
inline bool OpenExternalLink(const GURL& url) {
  return ExternalLink() && ExternalLink()(url);
}

// Shows one of Chromium's transient confirmations ("Image copied") as a Bark
// toast. False keeps Chromium's own toast, as in windows without Bark's UI.
using ToastHook = bool (*)(BrowserWindowInterface*, const std::u16string&);
inline ToastHook& ToastPresenter() {
  static ToastHook hook = nullptr;
  return hook;
}
inline bool ShowToast(BrowserWindowInterface* browser, const std::u16string& text) {
  return ToastPresenter() && ToastPresenter()(browser, text);
}

// A window is closing on its own, after its pages agreed to close and before
// its tabs leave the session. Bark moves its shared pins to another window.
using WindowClosingHook = void (*)(BrowserWindowInterface*);
inline WindowClosingHook& WindowClosing() {
  static WindowClosingHook hook = nullptr;
  return hook;
}
inline void NotifyWindowClosing(BrowserWindowInterface* browser) {
  if (WindowClosing()) WindowClosing()(browser);
}

// Chromium has selected the tabbed window that will receive an external URL.
using ExternalTabDestinationHook = void (*)(BrowserWindowInterface*);
inline ExternalTabDestinationHook& ExternalTabDestination() {
  static ExternalTabDestinationHook hook = nullptr;
  return hook;
}
}  // namespace bark
#endif
