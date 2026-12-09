#ifndef CRACK_NATIVE_EDIT_STATE_CACHE_H_
#define CRACK_NATIVE_EDIT_STATE_CACHE_H_

#include <cstdint>
#include <optional>
#include <string>

// The page's answer to "would native Undo/Redo be handled now", as last
// reported by the renderer for one browser's focused frame.
//
// The answer is only as current as the events the browser has seen: it is
// tied to the frame, its document (epoch) and native edit generation, and to
// the application's sequence number of events that may edit a page. Any later
// such event, a different focused frame or a new document makes it unknown
// again until a new reply arrives. Only the reply to the latest query counts.
class CrackNativeEditStateCache {
 public:
  struct State {
    bool known = false;
    bool can_undo = false;
    bool can_redo = false;
  };

  void Begin(const std::string& nonce, const std::string& frame,
             const std::string& epoch, uint64_t generation, uint64_t sequence) {
    pending_ = Query{nonce, frame, epoch, generation, sequence};
  }

  // A query asked at this event sequence still awaits its reply.
  bool InFlight(uint64_t sequence) const {
    return pending_ && pending_->sequence == sequence;
  }

  // Stores the reply to the latest query if its frame still has the document
  // and generation the query was asked about. Returns true when stored.
  bool Accept(const std::string& nonce, const std::string& frame,
              const std::string& epoch, const std::string& current_epoch,
              uint64_t current_generation, bool can_undo, bool can_redo) {
    if (!pending_ || pending_->nonce != nonce || pending_->frame != frame ||
        pending_->epoch != epoch || epoch != current_epoch ||
        pending_->generation != current_generation) {
      return false;
    }
    answer_ = Answer{frame, epoch, pending_->generation, pending_->sequence,
                     can_undo, can_redo};
    pending_.reset();
    return true;
  }

  // An "unavailable" reply to the latest query. Returns its frame.
  std::optional<std::string> Unavailable(const std::string& nonce) {
    if (!pending_ || pending_->nonce != nonce) return std::nullopt;
    std::string frame = pending_->frame;
    pending_.reset();
    return frame;
  }

  void Invalidate(const std::string& frame) {
    if (pending_ && pending_->frame == frame) pending_.reset();
    if (answer_ && answer_->frame == frame) answer_.reset();
  }

  State Lookup(const std::string& frame, const std::string& epoch,
               uint64_t generation, uint64_t sequence) const {
    if (!answer_ || answer_->frame != frame || answer_->epoch != epoch ||
        answer_->generation != generation || answer_->sequence != sequence) {
      return State{};
    }
    return State{true, answer_->can_undo, answer_->can_redo};
  }

 private:
  struct Query {
    std::string nonce, frame, epoch;
    uint64_t generation;
    uint64_t sequence;
  };
  struct Answer {
    std::string frame, epoch;
    uint64_t generation;
    uint64_t sequence;
    bool can_undo;
    bool can_redo;
  };
  std::optional<Query> pending_;
  std::optional<Answer> answer_;
};

#endif  // CRACK_NATIVE_EDIT_STATE_CACHE_H_
