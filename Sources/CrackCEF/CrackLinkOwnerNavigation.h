#pragma once
#include <cstdint>
#include <string>
#include <utility>

// CEF transport provenance. Arc's direct load/history path does not call its
// product-policy bridge for renderer navigations. CEF OnBeforeBrowse does, so
// one explicit owner request must retain its origin.
class CrackLinkOwnerNavigation {
 public:
  void BeginURL(std::string url) {
    Clear();
    pending_url_ = std::move(url);
  }
  void BeginHistory() {
    Clear();
    pending_history_ = true;
  }
  bool Admit(const std::string& url, uint64_t request_id,
             bool redirect, bool history_traversal) {
    if (redirect)
      return active_ && request_id == active_request_;
    const bool owner = (pending_history_ && history_traversal) ||
                       (!pending_url_.empty() && pending_url_ == url);
    pending_url_.clear();
    pending_history_ = false;
    active_ = owner;
    active_request_ = request_id;
    return owner;
  }
  void Clear() {
    pending_url_.clear();
    pending_history_ = false;
    active_ = false;
    active_request_ = 0;
  }
 private:
  std::string pending_url_;
  bool pending_history_ = false;
  bool active_ = false;
  uint64_t active_request_ = 0;
};
