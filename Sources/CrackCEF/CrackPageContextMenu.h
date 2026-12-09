#pragma once
#include <cstddef>
#include <initializer_list>
#include <string>
#include <string_view>

// A web page's context menu is Chromium's own menu in Arc, built with a few
// changes. Chromium has built the menu here; Arrange() turns it into Arc's:
// - Items Arc never adds are removed: the QR code generator, Google Lens
//   image, region and video frame search, reading mode, saving to memory
//   banks, Gemini items, and translating a selection. A page's QR code item
//   takes its own section with it.
// - The image search item searches the default search engine for the image,
//   labeled "Search <engine> for Image", in place of Google Lens.
// - The search item for selected text outside a link is the menu's first
//   item. On macOS, Look Up and its separator are placed above it afterwards.
// Separators are then kept as Chromium adds them: none first or last, and
// never two in a row.
namespace crack_page_context_menu {

// Chromium's command ids (chrome/app/chrome_command_ids.h).
constexpr int kSeparator = -1;
constexpr int kSearchWebForImage = 50124;
constexpr int kSearchLensForImage = 50127;
constexpr int kGlicShareImage = 50128;
constexpr int kSearchLensForVideoFrame = 50134;
constexpr int kSearchWebForVideoFrame = 50135;
constexpr int kTranslate = 50161;
constexpr int kOpenInReadingMode = 50169;
constexpr int kLensRegionSearch = 50174;
constexpr int kWebRegionSearch = 50175;
constexpr int kPartialTranslate = 50179;
constexpr int kSaveToMemoryBanks = 50183;
constexpr int kSearchWebFor = 50191;
constexpr int kListenToThisPage = 50195;
constexpr int kReloadGlic = 50232;
constexpr int kArchiveGlic = 50233;
constexpr int kGlic = 50234;
constexpr int kGenerateQRCode = 51034;
constexpr int kContextualTasksSubmenu = 57309;

// What the menu was opened on, as Chromium saw it.
struct Target {
  bool has_selection = false;  // selected text, after Chromium trimmed it
  bool link_is_valid = false;  // a valid link URL
};

// Chromium labels its image search item "Search Image with <engine>"; Arc's
// label is "&Search <engine> for Image". A label in another form is kept.
inline std::string WebImageSearchLabel(std::string_view chromium_label) {
  constexpr std::string_view prefix = "Search Image with ";
  if (chromium_label.size() <= prefix.size() || chromium_label.substr(0, prefix.size()) != prefix)
    return std::string(chromium_label);
  return "&Search " + std::string(chromium_label.substr(prefix.size())) + " for Image";
}

// `Menu` is the menu Chromium built:
//   size_t Count() const;
//   int CommandAt(size_t index) const;  // kSeparator for a separator
//   std::string LabelAt(size_t index) const;
//   void RemoveAt(size_t index);
//   void InsertItemAt(size_t index, int command, const std::string& label);
// InsertItemAt is only called with an index below Count().
template <typename Menu>
int IndexOf(const Menu& menu, int command) {
  for (size_t i = 0; i < menu.Count(); ++i) {
    if (menu.CommandAt(i) == command)
      return static_cast<int>(i);
  }
  return -1;
}

template <typename Menu>
bool IsSeparatorAt(const Menu& menu, size_t index) {
  return index < menu.Count() && menu.CommandAt(index) == kSeparator;
}

template <typename Menu>
void RemoveCommands(Menu& menu, std::initializer_list<int> commands) {
  for (size_t i = 0; i < menu.Count();) {
    bool remove = false;
    for (int command : commands)
      remove = remove || menu.CommandAt(i) == command;
    if (remove)
      menu.RemoveAt(i);
    else
      ++i;
  }
}

// A page's QR code item is alone in a sharing section when the page offers
// no sending to devices. Arc has no such section: the item before it is
// followed by Translate directly, or by the next group's own separator.
// An image's QR code item has no separators of its own.
template <typename Menu>
void RemoveQRCode(Menu& menu) {
  const int found = IndexOf(menu, kGenerateQRCode);
  if (found < 0)
    return;
  const size_t index = static_cast<size_t>(found);
  const bool own_section = index > 0 && IsSeparatorAt(menu, index - 1) &&
                           (index + 1 == menu.Count() || IsSeparatorAt(menu, index + 1));
  menu.RemoveAt(index);
  if (!own_section)
    return;
  menu.RemoveAt(index - 1);
  if (IsSeparatorAt(menu, index - 1) && index < menu.Count() && menu.CommandAt(index) == kTranslate)
    menu.RemoveAt(index - 1);
}

template <typename Menu>
void UseWebImageSearch(Menu& menu) {
  int found = IndexOf(menu, kSearchLensForImage);
  if (found < 0)
    found = IndexOf(menu, kSearchWebForImage);
  if (found < 0)
    return;
  const size_t index = static_cast<size_t>(found);
  const std::string label = WebImageSearchLabel(menu.LabelAt(index));
  menu.InsertItemAt(index, kSearchWebForImage, label);
  menu.RemoveAt(index + 1);
}

template <typename Menu>
void MoveSelectionSearchFirst(Menu& menu, const Target& target) {
  if (target.link_is_valid)
    return;
  const int found = IndexOf(menu, kSearchWebFor);
  if (found <= 0)
    return;
  const std::string label = menu.LabelAt(static_cast<size_t>(found));
  menu.InsertItemAt(0, kSearchWebFor, label);
  menu.RemoveAt(static_cast<size_t>(found) + 1);
}

template <typename Menu>
void TidySeparators(Menu& menu) {
  for (size_t i = 0; i < menu.Count();) {
    if (IsSeparatorAt(menu, i) && (i == 0 || IsSeparatorAt(menu, i - 1)))
      menu.RemoveAt(i);
    else
      ++i;
  }
  while (menu.Count() > 0 && IsSeparatorAt(menu, menu.Count() - 1))
    menu.RemoveAt(menu.Count() - 1);
}

template <typename Menu>
void Arrange(Menu& menu, const Target& target) {
  RemoveCommands(menu, {kGlicShareImage, kSearchLensForVideoFrame, kSearchWebForVideoFrame,
                        kOpenInReadingMode, kListenToThisPage, kLensRegionSearch, kWebRegionSearch,
                        kContextualTasksSubmenu, kPartialTranslate, kSaveToMemoryBanks, kReloadGlic,
                        kArchiveGlic, kGlic});
  // Chromium translates a selection; Arc offers only the page's Translate.
  if (target.has_selection)
    RemoveCommands(menu, {kTranslate});
  RemoveQRCode(menu);
  UseWebImageSearch(menu);
  MoveSelectionSearchFirst(menu, target);
  TidySeparators(menu);
}

}  // namespace crack_page_context_menu
