//! The first Rust slice of Crab's agent-facing wire contract.
//!
//! This crate deliberately implements only MCP request classification and the
//! value/ID/error types needed by that boundary. It does not dispatch methods.

use serde_json::{Map, Number, Value};
use std::fmt;

pub mod grant;
pub mod tool;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(i32)]
pub enum JsonRpcErrorCode {
    ParseError = -32700,
    MethodNotFound = -32601,
    InvalidParams = -32602,
    InternalError = -32603,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct McpError {
    pub code: i32,
    pub message: String,
}

impl McpError {
    pub fn new(code: i32, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }

    pub fn from_code(code: JsonRpcErrorCode, message: impl Into<String>) -> Self {
        Self::new(code as i32, message)
    }
}

/// Why a line cannot be dispatched. Only malformed JSON is a protocol error;
/// the other cases are intentionally silent, matching `MCPRequest.decode`.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum McpDecodeError {
    MalformedJson,
    Blank,
    NotAnObject,
    NotARequest,
}

impl fmt::Display for McpDecodeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::MalformedJson => "malformed JSON",
            Self::Blank => "blank line",
            Self::NotAnObject => "JSON value is not an object",
            Self::NotARequest => "JSON object has no string method",
        })
    }
}

impl std::error::Error for McpDecodeError {}

/// JSON-RPC id. Swift's `NSNumber` decoder turns integral numbers with
/// magnitude below 2^53 into integers, including lexical `1.0`; preserve that
/// existing interpretation rather than the original number spelling.
#[derive(Clone, Debug, PartialEq)]
pub enum McpId {
    Integer(i64),
    Double(f64),
    String(String),
    Null,
}

impl McpId {
    fn from_value(value: &Value) -> Self {
        match value {
            Value::Null => Self::Null,
            Value::String(s) => Self::String(s.clone()),
            Value::Number(number) => {
                let n = number.as_f64().unwrap_or(f64::NAN);
                if n.is_finite() && n.fract() == 0.0 && n.abs() < 9_007_199_254_740_992.0 {
                    Self::Integer(n as i64)
                } else {
                    Self::Double(n)
                }
            }
            // Swift collapses illegal boolean/container IDs to null.
            _ => Self::Null,
        }
    }

    pub fn to_json_value(&self) -> Value {
        match self {
            Self::Integer(n) => Value::Number(Number::from(*n)),
            Self::Double(n) => Number::from_f64(*n)
                .map(Value::Number)
                .unwrap_or(Value::Null),
            Self::String(s) => Value::String(s.clone()),
            Self::Null => Value::Null,
        }
    }
}

pub type McpValue = Value;

#[derive(Clone, Debug, PartialEq)]
pub struct McpRequest {
    pub id: Option<McpId>,
    pub method: String,
    pub params: Option<McpValue>,
}

impl McpRequest {
    pub fn is_notification(&self) -> bool {
        self.id.is_none()
    }

    /// Decode one line into a request. This mirrors the Swift source: it does
    /// not validate `jsonrpc`, and distinguishes malformed JSON from valid
    /// values/objects that are ignored by the transport.
    pub fn decode(line: &str) -> Result<Self, McpDecodeError> {
        if line.trim_matches(char::is_whitespace).is_empty() {
            return Err(McpDecodeError::Blank);
        }
        let value: Value = serde_json::from_str(line).map_err(|_| McpDecodeError::MalformedJson)?;
        let object = value.as_object().ok_or(McpDecodeError::NotAnObject)?;
        let method = object
            .get("method")
            .and_then(Value::as_str)
            .ok_or(McpDecodeError::NotARequest)?;
        Ok(Self {
            id: object.get("id").map(McpId::from_value),
            method: method.to_owned(),
            params: object.get("params").cloned(),
        })
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct McpResponse {
    /// `None` means the id is unknown (parse errors only); wire output is null.
    pub id: Option<McpId>,
    pub result: Option<McpValue>,
    pub error: Option<McpError>,
}

impl McpResponse {
    pub fn result(value: McpValue, id: Option<McpId>) -> Self {
        Self {
            id,
            result: Some(value),
            error: None,
        }
    }

    pub fn failure(error: McpError, id: Option<McpId>) -> Self {
        Self {
            id,
            result: None,
            error: Some(error),
        }
    }

    pub fn to_json_value(&self) -> Value {
        let mut object = Map::new();
        object.insert("jsonrpc".into(), Value::String("2.0".into()));
        object.insert(
            "id".into(),
            self.id
                .as_ref()
                .map(McpId::to_json_value)
                .unwrap_or(Value::Null),
        );
        if let Some(error) = &self.error {
            let mut wire_error = Map::new();
            wire_error.insert("code".into(), Value::from(error.code));
            wire_error.insert("message".into(), Value::String(error.message.clone()));
            object.insert("error".into(), Value::Object(wire_error));
        } else {
            object.insert("result".into(), self.result.clone().unwrap_or(Value::Null));
        }
        Value::Object(object)
    }

    /// Compact JSON without newline framing; the transport owns framing.
    pub fn json_line(&self) -> String {
        serde_json::to_string(&self.to_json_value()).expect("JSON values always serialize")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::path::PathBuf;

    fn fixture(name: &str) -> String {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("tests/fixtures")
            .join(name);
        fs::read_to_string(path).expect("fixture exists")
    }

    #[test]
    fn classifies_swift_derived_wire_cases() {
        let cases: Vec<Value> =
            serde_json::from_str(&fixture("request-classification.json")).unwrap();
        for case in cases {
            let line = case["line"].as_str().unwrap();
            let expected = case["classification"].as_str().unwrap();
            let actual = match McpRequest::decode(line) {
                Ok(request) if request.is_notification() => "notification",
                Ok(_) => "request",
                Err(McpDecodeError::MalformedJson) => "malformed",
                Err(McpDecodeError::Blank) => "blank",
                Err(McpDecodeError::NotAnObject) => "not_object",
                Err(McpDecodeError::NotARequest) => "not_request",
            };
            assert_eq!(actual, expected, "fixture case {}", case["name"]);
        }
    }

    #[test]
    fn preserves_swift_numeric_id_normalization() {
        let integer = McpRequest::decode(r#"{"id":1,"method":"ping"}"#).unwrap();
        let decimal_integral = McpRequest::decode(r#"{"id":1.0,"method":"ping"}"#).unwrap();
        let fractional = McpRequest::decode(r#"{"id":1.5,"method":"ping"}"#).unwrap();
        let below_boundary =
            McpRequest::decode(r#"{"id":9007199254740991,"method":"ping"}"#).unwrap();
        let at_boundary = McpRequest::decode(r#"{"id":9007199254740992,"method":"ping"}"#).unwrap();
        assert_eq!(integer.id, Some(McpId::Integer(1)));
        assert_eq!(decimal_integral.id, Some(McpId::Integer(1)));
        assert_eq!(fractional.id, Some(McpId::Double(1.5)));
        assert_eq!(
            below_boundary.id,
            Some(McpId::Integer(9_007_199_254_740_991))
        );
        assert_eq!(at_boundary.id, Some(McpId::Double(9_007_199_254_740_992.0)));
    }

    #[test]
    fn distinguishes_absent_null_and_illegal_ids() {
        let absent = McpRequest::decode(r#"{"method":"ping"}"#).unwrap();
        let explicit_null = McpRequest::decode(r#"{"id":null,"method":"ping"}"#).unwrap();
        let boolean = McpRequest::decode(r#"{"id":true,"method":"ping"}"#).unwrap();
        let container = McpRequest::decode(r#"{"id":[],"method":"ping"}"#).unwrap();

        assert_eq!(absent.id, None);
        assert!(absent.is_notification());
        assert_eq!(explicit_null.id, Some(McpId::Null));
        assert!(!explicit_null.is_notification());
        // Swift MCPID maps illegal JSON ID shapes to .null while keeping the
        // member present, so they remain requests rather than notifications.
        assert_eq!(boolean.id, Some(McpId::Null));
        assert_eq!(container.id, Some(McpId::Null));
        assert!(!boolean.is_notification());
        assert!(!container.is_notification());
    }

    #[test]
    fn retains_nested_params_without_flattening_or_stringifying() {
        let request = McpRequest::decode(
            r#"{"id":"nested","method":"tools/call","params":{"arguments":{"flags":[true,{"limit":3}]}}}"#,
        )
        .unwrap();
        assert_eq!(
            request.params,
            Some(serde_json::json!({
                "arguments": { "flags": [true, { "limit": 3 }] }
            }))
        );
    }

    #[test]
    fn response_result_and_error_shapes_are_sorted_and_unframed() {
        let result =
            McpResponse::result(serde_json::json!({"z": 2, "a": 1}), Some(McpId::Integer(7)));
        assert_eq!(
            result.json_line(),
            r#"{"id":7,"jsonrpc":"2.0","result":{"a":1,"z":2}}"#
        );

        let response = McpResponse::failure(
            McpError::from_code(JsonRpcErrorCode::ParseError, "parse error"),
            None,
        );
        let line = response.json_line();
        assert!(!line.ends_with('\n'));
        assert_eq!(
            line,
            r#"{"error":{"code":-32700,"message":"parse error"},"id":null,"jsonrpc":"2.0"}"#
        );
        let value: Value = serde_json::from_str(&line).unwrap();
        assert_eq!(value["jsonrpc"], "2.0");
        assert!(value["id"].is_null());
        assert_eq!(value["error"]["code"], -32700);

        // Like MCPResponse.jsonObject in Swift, error wins and `result` is omitted
        // if a caller constructs an invalid response carrying both values.
        let both = McpResponse {
            id: Some(McpId::Integer(3)),
            result: Some(serde_json::json!({"ignored": true})),
            error: Some(McpError::new(-32603, "internal")),
        };
        let both_wire = both.to_json_value();
        assert!(both_wire.get("error").is_some());
        assert!(both_wire.get("result").is_none());
    }

    #[test]
    fn carries_the_current_tool_name_contract_verbatim() {
        let names = fixture("tool-name-contract.txt");
        let source_fixture = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../Tests/AgentSurfaceTests/Fixtures/tool-name-contract.txt");
        assert_eq!(fs::read(&source_fixture).unwrap(), names.as_bytes());
        assert_eq!(names.lines().count(), 69);
        assert_eq!(names.lines().next(), Some("answer_turn"));
        assert_eq!(names.lines().last(), Some("wait_for_selector"));
    }
}
