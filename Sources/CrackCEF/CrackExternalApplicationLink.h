#pragma once
#include <string>
#include <string_view>

// A page that asks for new content (a popup, or a link opened in a new tab or
// window) at a URL another application opens gets no new tab, as in Arc. The
// page that asked starts the launch instead, the way a link in that page
// would, and Chromium still decides whether to ask first.
namespace crack_external_application_link {

// The URL's scheme in lower case, or empty when the URL does not begin with
// one: a letter, then letters, digits, "+", "-" or ".", then ":".
inline std::string Scheme(std::string_view url) {
  std::string scheme;
  for (size_t i = 0; i < url.size(); ++i) {
    const char c = url[i];
    if (c == ':')
      return scheme;
    const bool letter = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
    const bool more = (c >= '0' && c <= '9') || c == '+' || c == '-' || c == '.';
    if (!letter && (i == 0 || !more))
      return std::string();
    scheme.push_back(c >= 'A' && c <= 'Z' ? static_cast<char>(c - 'A' + 'a') : c);
  }
  return std::string();
}

// Whether a request for new content at `url` goes to another application
// instead. `has_application(url)` says whether macOS has an application for
// the URL; it is asked only for a URL that is not a web page or a file.
// Crack's own scheme keeps its internal route.
template <typename HasApplication>
bool HandsOff(std::string_view url, HasApplication&& has_application) {
  const std::string scheme = Scheme(url);
  if (scheme.empty() || scheme == "http" || scheme == "https" || scheme == "file")
    return false;
  if (scheme == "crack")
    return false;
  return has_application(url);
}

}  // namespace crack_external_application_link
