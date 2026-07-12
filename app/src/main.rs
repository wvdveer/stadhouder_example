//! stadhouder-example: a small live chat room, built on the stadhouder
//! library, meant to actually be used by a person - open site-assets/chat.html
//! (staged as public_html/chat.html) in two or more browser tabs, pick a
//! name, and chat. Demonstrates the whole StadhouderStateEngine surface a
//! real application is likely to use: connections joining/leaving with
//! reasons, broadcast messages, a roster query, and a timer-driven "is
//! anyone typing" indicator (with cancellation, since a second keystroke
//! should reschedule the indicator's expiry rather than stack a second one).
//!
//! Wire messages a client sends (via the client CGI program's "send"):
//!   {"cmd":"chat","text":"..."}   -> broadcast {"type":"chat",...} to the room
//!   {"cmd":"typing"}              -> (re)starts this user's 3s typing indicator
//!   {"cmd":"who"}                 -> replies to the sender only: the roster
//! Messages the room broadcasts (arrive via "poll"):
//!   {"type":"joined","user":"...","connection_id":"..."}
//!   {"type":"left","user":"...","connection_id":"...","reason":"..."}
//!   {"type":"chat","user":"...","text":"...","time_ms":...}
//!   {"type":"typing","user":"...","connection_id":"..."}
//!   {"type":"typing_stopped","connection_id":"..."}
//!   {"type":"roster","users":[...]}    (reply to "who", sender only)
//!   {"type":"error","message":"..."}   (reply to an unrecognised cmd, sender only)
use std::collections::HashMap;

use serde_json::{json, Value};
use stadhouder::{
    stadhouder_run, ClosedConnection, ConnectionId, EngineOutput, ExpiredTimer, InboundMessage,
    NewConnection, OutboundMessage, StadhouderStateEngine, TimerRequest,
};

/// How long a "typing" indicator stays up without a follow-up keystroke.
const TYPING_TIMEOUT_MS: i64 = 3_000;

struct ChatRoom {
    /// connection_id -> display name (the connect-time user_id - verified
    /// identity if the deployment configured USER_ID_URL, otherwise
    /// whatever the client claimed).
    roster: HashMap<ConnectionId, String>,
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
}

impl StadhouderStateEngine for ChatRoom {
    fn init(&mut self, timestamp_ms: i64) {
        eprintln!("stadhouder-example: chat room starting at engine time {timestamp_ms}");
    }

    fn process_messages(
        &mut self,
        timestamp_ms: i64,
        new_connections: &[NewConnection],
        closed_connections: &[ClosedConnection],
        messages: &[InboundMessage],
        expired_timers: &[ExpiredTimer],
    ) -> EngineOutput {
        let mut output = EngineOutput::default();

        for connection in new_connections {
            self.roster.insert(connection.connection_id.clone(), connection.user_id.clone());
        }
        // Broadcast joins after the whole batch has been added to the
        // roster, so someone who reconnects doesn't announce themselves
        // ahead of anyone else who joined in the very same tick.
        for connection in new_connections {
            self.broadcast(
                &mut output,
                json!({
                    "type": "joined",
                    "user": connection.user_id,
                    "connection_id": connection.connection_id,
                }),
            );
        }

        for closed in closed_connections {
            let user = self.roster.remove(&closed.connection_id);
            output.cancel_timers.push(Self::typing_timer_id(&closed.connection_id));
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
            if let Some(connection_id) = timer.payload["connection_id"].as_str() {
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
    let mut room = ChatRoom { roster: HashMap::new() };
    if let Err(e) = stadhouder_run(&mut room) {
        eprintln!("stadhouder-example: {e}");
        std::process::exit(1);
    }
}
