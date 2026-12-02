#ifndef BARK_TAB_CLOSE_SELECTION_H_
#define BARK_TAB_CLOSE_SELECTION_H_

class TabStripModel;

namespace bark {
// Chooses the tab to activate when the tabs at [start, start + count) close
// while one of them is active, so the window stays in the same Space. Returns
// an index from before the removal, or -1 to keep Chromium's own choice.
// The native sidebar registers the implementation, as with pinned_tab_close.h.
using TabCloseSelectionHook = int (*)(const TabStripModel*, int start, int count);
inline TabCloseSelectionHook& TabCloseSelector() {
  static TabCloseSelectionHook hook = nullptr;
  return hook;
}
inline int ChooseTabAfterClose(const TabStripModel* model, int start, int count) {
  return TabCloseSelector() ? TabCloseSelector()(model, start, count) : -1;
}
}  // namespace bark
#endif
