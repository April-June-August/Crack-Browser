#ifndef CRACK_NATIVE_NAVIGATION_STATE_H_
#define CRACK_NATIVE_NAVIGATION_STATE_H_

#include <cstdint>
#include <map>
#include <string>

// CEF's CanDownload omits the native download cause. A normal navigation that
// becomes an attachment reaches CanDownload before ERR_ABORTED. Renderer Alt
// navigation reaches CanDownload without OnBeforeBrowse or a response. Retain
// only currently pending native navigations to keep those paths distinct.
class CrackNativeNavigationState {
 public:
  void Begin(const std::string& frame, const std::string& url,
             uint64_t request_id) {
    if (frame.empty() || frame == "-4") {
      // A placeholder has no stable identity or frame lifecycle callbacks.
      // Conservatively decline modified routing until native loading settles.
      has_placeholder_ = true;
      return;
    }
    pending_[frame] = {url, request_id};
  }

  void Complete(const std::string& frame, const std::string& url) {
    auto found = pending_.find(frame);
    // An older cancelled request must not remove a newer navigation in the
    // same frame. CEF does not expose its request ID in load callbacks.
    if (found != pending_.end() && found->second.url == url) pending_.erase(found);
  }

  void RemoveFrame(const std::string& frame) { pending_.erase(frame); }

  void LoadingStopped() {
    pending_.clear();
    has_placeholder_ = false;
  }

  bool CouldBeNavigationResponse(const std::string& url) const {
    if (has_placeholder_) return true;
    for (const auto& entry : pending_) {
      if (entry.second.url == url) return true;
    }
    return false;
  }

 private:
  struct Pending {
    std::string url;
    uint64_t request_id;
  };
  std::map<std::string, Pending> pending_;
  bool has_placeholder_ = false;
};

#endif  // CRACK_NATIVE_NAVIGATION_STATE_H_
