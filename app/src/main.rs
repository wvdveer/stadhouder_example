//! stadhouder-example: a small live chat room, built on the stadhouder
//! library, meant to actually be used by a person - open site-assets/chat.html
//! (staged as public_html/chat.html) in two or more browser tabs, pick a
//! name, and chat. Demonstrates the whole StadhouderStateEngine surface a
//! real application is likely to use: connections joining/leaving with
//! reasons, broadcast messages, a roster query, a timer-driven "is anyone
//! typing" indicator (with cancellation, since a second keystroke should
//! reschedule the indicator's expiry rather than stack a second one),
//! the service's own memory usage (`process_messages`'s `memory_pct`
//! parameter - see stadhouder's `MEMORY_LIMIT_MB`), and messages a user
//! schedules for future delivery (also demonstrating cancellation, and a
//! self-rescheduling timer for the periodic memory report).
//!
//! Wire messages a client sends (via the client CGI program's "send"):
//!   {"cmd":"chat","text":"..."}                    -> broadcast {"type":"chat",...} to the room
//!   {"cmd":"typing"}                                -> (re)starts this user's 3s typing indicator
//!   {"cmd":"who"}                                   -> replies to the sender only: the roster
//!   {"cmd":"schedule","text":"...","delay_ms":N}    -> schedules "text" to be broadcast as a
//!                                                     chat message in N ms; replies {"type":"scheduled",...}
//!   {"cmd":"cancel_schedule","id":"..."}            -> cancels a still-pending scheduled message of
//!                                                     the sender's own; replies {"type":"schedule_cancelled",...}
//!                                                     or {"type":"error",...} if unknown/not theirs
//! Messages the room broadcasts (arrive via "poll"):
//!   {"type":"joined","user":"...","connection_id":"...","memory_pct":...}
//!   {"type":"left","user":"...","connection_id":"...","reason":"..."}
//!   {"type":"chat","user":"...","text":"...","time_ms":...}
//!   {"type":"chat","user":"...","text":"...","time_ms":...,"scheduled_id":"..."}  (a fired schedule)
//!   {"type":"typing","user":"...","connection_id":"..."}
//!   {"type":"typing_stopped","connection_id":"..."}
//!   {"type":"memory","pct":...}        (every 5s while the room is occupied)
//!   {"type":"roster","users":[...]}    (reply to "who", sender only)
//!   {"type":"scheduled","id":"...","text":"...","fire_ms":...}      (reply to "schedule", sender only)
//!   {"type":"schedule_cancelled","id":"..."}                        (reply to "cancel_schedule", sender only)
//!   {"type":"error","message":"..."}   (reply to an unrecognised/invalid cmd, sender only)
use std::collections::HashMap;

use serde_json::{json, Value};
use stadhouder::{
    stadhouder_run, ClosedConnection, ConnectionId, EngineOutput, ExpiredTimer, InboundMessage,
    NewConnection, OutboundMessage, StadhouderStateEngine, TimerId, TimerRequest,
};

/// How long a "typing" indicator stays up without a follow-up keystroke.
const TYPING_TIMEOUT_MS: i64 = 3_000;
/// How often the room broadcasts the service's memory usage while occupied.
const MEMORY_REPORT_INTERVAL_MS: i64 = 5_000;
/// A single, room-wide timer id - not per-connection like the others below.
const MEMORY_REPORT_TIMER_ID: &str = "memory_report";

struct ChatRoom {
    /// connection_id -> display name (the connect-time user_id - verified
    /// identity if the deployment configured USER_ID_URL, otherwise
    /// whatever the client claimed).
    roster: HashMap<ConnectionId, String>,
    /// Pending scheduled-message timer ids -> the connection that scheduled
    /// them, so `cancel_schedule` can be restricted to the sender's own
    /// messages and a disconnecting sender's still-pending ones can be
    /// cancelled along with their typing timer.
    scheduled: HashMap<TimerId, ConnectionId>,
    /// Ever-increasing, so a fast typist scheduling several messages in a
    /// row still gets distinct timer ids.
    next_schedule_seq: u64,
}

impl ChatRoom {
    fn broadcast(&self, output: &mut EngineOutput, message: Value) {
        for connection_id in self.roster.keys() {
            output.messages.push(OutboundMessage {
                connection_id: connection_id.clone(),
                message: message.clone(),
            });
        }
    }

    fn reply(&self, output: &mut EngineOutput, connection_id: &str, message: Value) {
        output.messages.push(OutboundMessage {
            connection_id: connection_id.to_string(),
            message,
        });
    }

    fn typing_timer_id(connection_id: &str) -> String {
        format!("typing:{connection_id}")
    }

    /// A fresh, unique timer id for a newly scheduled message from
    /// `connection_id` - also used as the "id" the client sees, so it can
    /// hand it back verbatim in a later `cancel_schedule`.
    fn next_schedule_id(&mut self, connection_id: &str) -> String {
        let id = format!("scheduled:{connection_id}:{}", self.next_schedule_seq);
        self.next_schedule_seq += 1;
        id
    }
}

impl StadhouderStateEngine for ChatRoom {
    fn init(&mut self, timestamp_ms: i64) {
        eprintln!("stadhouder-example: chat room starting at engine time {timestamp_ms}");
    }

    fn process_messages(
        &mut self,
        timestamp_ms: i64,
        memory_pct: f64,
        new_connections: &[NewConnection],
        closed_connections: &[ClosedConnection],
        messages: &[InboundMessage],
        expired_timers: &[ExpiredTimer],
    ) -> EngineOutput {
        let mut output = EngineOutput::default();
        let room_was_empty = self.roster.is_empty();

        for connection in new_connections {
            self.roster.insert(connection.connection_id.clone(), connection.user_id.clone());
        }
        // Broadcast joins after the whole batch has been added to the
        // roster, so someone who reconnects doesn't announce themselves
        // ahead of anyone else who joined in the very same tick. Each
        // carries a fresh memory reading so a joiner (and everyone already
        // present) doesn't have to wait out the periodic report below.
        for connection in new_connections {
            self.broadcast(
                &mut output,
                json!({
                    "type": "joined",
                    "user": connection.user_id,
                    "connection_id": connection.connection_id,
                    "memory_pct": memory_pct,
                }),
            );
        }
        // The room went from empty to occupied: kick off the recurring
        // memory report. It reschedules itself below for as long as the
        // room stays occupied, and simply stops once it fires into an
        // empty room.
        if room_was_empty && !new_connections.is_empty() {
            output.timers.push(TimerRequest {
                timer_id: MEMORY_REPORT_TIMER_ID.to_string(),
                expiry_ms: timestamp_ms + MEMORY_REPORT_INTERVAL_MS,
                payload: Value::Null,
            });
        }

        for closed in closed_connections {
            let user = self.roster.remove(&closed.connection_id);
            output.cancel_timers.push(Self::typing_timer_id(&closed.connection_id));
            // Any messages this connection scheduled but hasn't seen fire
            // yet die with it, same as its typing timer.
            let their_schedules: Vec<TimerId> = self
                .scheduled
                .iter()
                .filter(|(_, owner)| **owner == closed.connection_id)
                .map(|(id, _)| id.clone())
                .collect();
            for id in their_schedules {
                self.scheduled.remove(&id);
                output.cancel_timers.push(id);
            }
            if let Some(user) = user {
                self.broadcast(
                    &mut output,
                    json!({
                        "type": "left",
                        "user": user,
                        "connection_id": closed.connection_id,
                        "reason": closed.reason.as_str(),
                    }),
                );
            }
        }

        for inbound in messages {
            let connection_id = &inbound.connection_id;
            let Some(user) = self.roster.get(connection_id).cloned() else {
                continue; // closed in this same batch - nothing to reply to
            };
            match inbound.message["cmd"].as_str().unwrap_or("") {
                "chat" => {
                    let text = inbound.message["text"].as_str().unwrap_or("").trim();
                    if !text.is_empty() {
                        self.broadcast(
                            &mut output,
                            json!({"type": "chat", "user": user, "text": text, "time_ms": timestamp_ms}),
                        );
                    }
                }
                "typing" => {
                    self.broadcast(
                        &mut output,
                        json!({"type": "typing", "user": user, "connection_id": connection_id}),
                    );
                    // Cancelling and re-setting the same timer_id in one
                    // call reschedules it - each keystroke pushes the
                    // "stopped typing" notice further out rather than
                    // stacking a second timer.
                    let timer_id = Self::typing_timer_id(connection_id);
                    output.cancel_timers.push(timer_id.clone());
                    output.timers.push(TimerRequest {
                        timer_id,
                        expiry_ms: timestamp_ms + TYPING_TIMEOUT_MS,
                        payload: json!({"connection_id": connection_id}),
                    });
                }
                "who" => {
                    let users: Vec<&String> = self.roster.values().collect();
                    self.reply(&mut output, connection_id, json!({"type": "roster", "users": users}));
                }
                "schedule" => {
                    let text = inbound.message["text"].as_str().unwrap_or("").trim().to_string();
                    let delay_ms = inbound.message["delay_ms"].as_i64().unwrap_or(0);
                    if text.is_empty() || delay_ms <= 0 {
                        self.reply(
                            &mut output,
                            connection_id,
                            json!({"type": "error", "message": "schedule needs non-empty text and a positive delay_ms"}),
                        );
                        continue;
                    }
                    let id = self.next_schedule_id(connection_id);
                    self.scheduled.insert(id.clone(), connection_id.clone());
                    let fire_ms = timestamp_ms + delay_ms;
                    output.timers.push(TimerRequest {
                        timer_id: id.clone(),
                        expiry_ms: fire_ms,
                        payload: json!({"connection_id": connection_id, "user": user, "text": text}),
                    });
                    self.reply(
                        &mut output,
                        connection_id,
                        json!({"type": "scheduled", "id": id, "text": text, "fire_ms": fire_ms}),
                    );
                }
                "cancel_schedule" => {
                    let id = inbound.message["id"].as_str().unwrap_or("");
                    let owned_by_sender = self.scheduled.get(id) == Some(connection_id);
                    if owned_by_sender {
                        self.scheduled.remove(id);
                        output.cancel_timers.push(id.to_string());
                        self.reply(&mut output, connection_id, json!({"type": "schedule_cancelled", "id": id}));
                    } else {
                        self.reply(
                            &mut output,
                            connection_id,
                            json!({"type": "error", "message": "unknown scheduled message"}),
                        );
                    }
                }
                other => {
                    self.reply(
                        &mut output,
                        connection_id,
                        json!({"type": "error", "message": format!("unknown command '{other}'")}),
                    );
                }
            }
        }

        for timer in expired_timers {
            if timer.timer_id == MEMORY_REPORT_TIMER_ID {
                self.broadcast(&mut output, json!({"type": "memory", "pct": memory_pct}));
                // Keep reporting for as long as anyone's still here; once
                // the room empties this simply isn't rescheduled.
                if !self.roster.is_empty() {
                    output.timers.push(TimerRequest {
                        timer_id: MEMORY_REPORT_TIMER_ID.to_string(),
                        expiry_ms: timestamp_ms + MEMORY_REPORT_INTERVAL_MS,
                        payload: Value::Null,
                    });
                }
            } else if timer.timer_id.starts_with("scheduled:") {
                self.scheduled.remove(&timer.timer_id);
                let user = timer.payload["user"].as_str();
                let text = timer.payload["text"].as_str();
                if let (Some(user), Some(text)) = (user, text) {
                    self.broadcast(
                        &mut output,
                        json!({
                            "type": "chat",
                            "user": user,
                            "text": text,
                            "time_ms": timestamp_ms,
                            "scheduled_id": timer.timer_id,
                        }),
                    );
                }
            } else if let Some(connection_id) = timer.payload["connection_id"].as_str() {
                // Everything else is a typing timeout.
                if self.roster.contains_key(connection_id) {
                    self.broadcast(&mut output, json!({"type": "typing_stopped", "connection_id": connection_id}));
                }
            }
        }

        output
    }

    fn shutdown(&mut self, timestamp_ms: i64) {
        eprintln!("stadhouder-example: chat room idle-exiting at engine time {timestamp_ms}");
    }
}

fn main() {
    let mut room = ChatRoom { roster: HashMap::new(), scheduled: HashMap::new(), next_schedule_seq: 0 };
    if let Err(e) = stadhouder_run(&mut room) {
        eprintln!("stadhouder-example: {e}");
        std::process::exit(1);
    }
}
