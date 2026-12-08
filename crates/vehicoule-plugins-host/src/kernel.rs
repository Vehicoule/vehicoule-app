//! Minimal pure-Rust Extism host kernel on `wasmi 2.0.4` with deterministic fuel metering,
//! flat slab memory (no TreeMap/boxing overhead), and pluggable HTTP transport.

use std::collections::BTreeMap;
use std::sync::Arc;
use std::time::{Duration, Instant};

use serde_json::Value;
use vehicoule_egress::{CallCancel, EgressClient, EgressError, EgressRequest, GrantToken, Method};
use wasmi::{
    Caller, Config, Engine, Linker, Module, Store, StoreLimits, StoreLimitsBuilder, TypedFunc,
};

use crate::HostError;
use crate::preflight::Limits;

/// Synchronous HTTP bridge invoked by the Extism guest `http_request` import.
pub trait HttpTransport: Send + Sync {
    fn execute(&self, req: EgressRequest) -> Result<vehicoule_egress::EgressResponse, EgressError>;
}

/// Transport that rejects every HTTP request (used during `bootstrap_manifest`).
pub struct DenyAllTransport;

impl HttpTransport for DenyAllTransport {
    fn execute(
        &self,
        _req: EgressRequest,
    ) -> Result<vehicoule_egress::EgressResponse, EgressError> {
        Err(EgressError::PolicyDenied(
            "network denied during manifest bootstrap".into(),
        ))
    }
}

/// Production transport bridging `wasmi` guest calls onto `EgressClient` via a Tokio handle.
pub struct EgressTransport {
    client: EgressClient,
    grant: GrantToken,
    cancel: CallCancel,
    handle: tokio::runtime::Handle,
}

impl EgressTransport {
    pub fn new(
        client: EgressClient,
        grant: GrantToken,
        cancel: CallCancel,
        handle: tokio::runtime::Handle,
    ) -> Self {
        Self {
            client,
            grant,
            cancel,
            handle,
        }
    }
}

impl HttpTransport for EgressTransport {
    fn execute(&self, req: EgressRequest) -> Result<vehicoule_egress::EgressResponse, EgressError> {
        self.handle
            .block_on(self.client.execute(req, &self.grant, &self.cancel))
    }
}

struct ExtismState {
    limits: Limits,
    store_limits: StoreLimits,
    input: Vec<u8>,
    output_offset: u64,
    output_len: u64,
    error_offset: u64,
    next_offset: u64,
    total_alloc_bytes: usize,
    blocks: Vec<(u64, Vec<u8>)>,
    last_idx: usize,
    vars: BTreeMap<String, Vec<u8>>,
    vars_bytes: usize,
    http_calls: usize,
    last_http_status: i32,
    last_http_headers: Vec<u8>,
    call_deadline: Instant,
    transport: Arc<dyn HttpTransport>,
    /// Captures the first host-level egress failure so `invoke` maps it cleanly to `CONTRACT.md` §2.
    host_egress_error: Option<EgressError>,
    budget_trapped: bool,
}

impl ExtismState {
    fn new(limits: Limits, transport: Arc<dyn HttpTransport>) -> Self {
        const WASM_PAGE_BYTES: u64 = 64 * 1024;
        let memory_bytes = limits.max_memory_pages.saturating_mul(WASM_PAGE_BYTES);
        let store_limits = StoreLimitsBuilder::new()
            .memory_size(usize::try_from(memory_bytes).unwrap_or(usize::MAX))
            .table_elements(usize::try_from(limits.max_table_elements).unwrap_or(usize::MAX))
            .build();
        Self {
            limits,
            store_limits,
            input: Vec::new(),
            output_offset: 0,
            output_len: 0,
            error_offset: 0,
            next_offset: 1,
            total_alloc_bytes: 0,
            blocks: Vec::with_capacity(32),
            last_idx: 0,
            vars: BTreeMap::new(),
            vars_bytes: 0,
            http_calls: 0,
            last_http_status: 0,
            last_http_headers: b"{}".to_vec(),
            call_deadline: Instant::now() + Duration::from_secs(15),
            transport,
            host_egress_error: None,
            budget_trapped: false,
        }
    }

    fn reset_call(&mut self, input: Vec<u8>, deadline: Instant, transport: Arc<dyn HttpTransport>) {
        self.input = input;
        self.output_offset = 0;
        self.output_len = 0;
        self.error_offset = 0;
        self.next_offset = 1;
        self.total_alloc_bytes = 0;
        self.blocks.clear();
        self.last_idx = 0;
        self.http_calls = 0;
        self.last_http_status = 0;
        self.last_http_headers = b"{}".to_vec();
        self.call_deadline = deadline;
        self.transport = transport;
        self.host_egress_error = None;
        self.budget_trapped = false;
    }

    fn alloc(&mut self, len: u64) -> Result<u64, wasmi::Error> {
        let remaining = self.limits.max_alloc_bytes - self.total_alloc_bytes;
        let Some(len) = usize::try_from(len).ok().filter(|len| *len <= remaining) else {
            self.budget_trapped = true;
            return Err(wasmi::Error::new("extism alloc cap exceeded"));
        };
        self.total_alloc_bytes += len;
        let base = self.next_offset;
        self.next_offset = base + (len as u64).max(1);
        self.last_idx = self.blocks.len();
        self.blocks.push((base, vec![0u8; len]));
        Ok(base)
    }

    fn alloc_bytes(&mut self, bytes: Vec<u8>) -> Result<u64, wasmi::Error> {
        let next_total = self.total_alloc_bytes.saturating_add(bytes.len());
        if next_total > self.limits.max_alloc_bytes {
            self.budget_trapped = true;
            return Err(wasmi::Error::new("extism alloc cap exceeded"));
        }
        self.total_alloc_bytes = next_total;
        let base = self.next_offset;
        self.next_offset = base + (bytes.len() as u64).max(1);
        self.last_idx = self.blocks.len();
        self.blocks.push((base, bytes));
        Ok(base)
    }

    fn input_bytes<const N: usize>(&self, offset: u64) -> Option<[u8; N]> {
        let offset = usize::try_from(offset).ok()?;
        self.input.get(offset..)?.first_chunk().copied()
    }

    fn output_bytes(&mut self) -> Vec<u8> {
        let len = usize::try_from(self.output_len).unwrap_or(usize::MAX);
        self.get_block(self.output_offset)
            .map(|block| block[..len.min(block.len())].to_vec())
            .unwrap_or_default()
    }

    fn find_block_idx(&mut self, addr: u64) -> Option<usize> {
        if let Some((base, buf)) = self.blocks.get(self.last_idx)
            && addr >= *base
            && addr < *base + buf.len() as u64
        {
            return Some(self.last_idx);
        }
        let pos = self.blocks.partition_point(|(base, _)| *base <= addr);
        if pos == 0 {
            return None;
        }
        let idx = pos - 1;
        let (base, buf) = &self.blocks[idx];
        if addr >= *base && addr < *base + buf.len() as u64 {
            self.last_idx = idx;
            Some(idx)
        } else {
            None
        }
    }

    fn get_block(&mut self, offset: u64) -> Option<&[u8]> {
        let idx = self.find_block_idx(offset)?;
        let (base, buf) = &self.blocks[idx];
        if *base == offset {
            Some(buf.as_slice())
        } else {
            None
        }
    }

    fn free(&mut self, offset: u64) {
        if let Ok(idx) = self.blocks.binary_search_by_key(&offset, |(b, _)| *b) {
            let (_, removed) = self.blocks.remove(idx);
            self.total_alloc_bytes = self.total_alloc_bytes.saturating_sub(removed.len());
            self.last_idx = 0;
        }
    }

    fn handle_http(&mut self, req_off: u64, body_off: u64) -> Result<u64, wasmi::Error> {
        self.http_calls += 1;
        if self.http_calls > self.limits.max_http_calls {
            self.host_egress_error = Some(EgressError::PolicyDenied(
                "max HTTP calls per plugin invocation exceeded".into(),
            ));
            return Err(wasmi::Error::new("http call cap exceeded"));
        }

        let Some(remaining) = self.call_deadline.checked_duration_since(Instant::now()) else {
            self.host_egress_error = Some(EgressError::DeadlineExceeded);
            return Err(wasmi::Error::new("call deadline exceeded"));
        };

        let req_bytes = self.get_block(req_off).unwrap_or(&[]).to_vec();
        let req_body = if body_off == 0 {
            Vec::new()
        } else {
            self.get_block(body_off).unwrap_or(&[]).to_vec()
        };
        if req_body.len() > self.limits.max_http_request_bytes {
            self.host_egress_error = Some(EgressError::PolicyDenied(
                "HTTP request body exceeds cap".into(),
            ));
            return Err(wasmi::Error::new("request body cap exceeded"));
        }

        let req_json: Value = serde_json::from_slice(&req_bytes).map_err(|_| {
            self.host_egress_error = Some(EgressError::PolicyDenied(
                "malformed http_request JSON".into(),
            ));
            wasmi::Error::new("malformed http_request JSON")
        })?;
        let url = req_json
            .get("url")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let method_str = req_json
            .get("method")
            .and_then(Value::as_str)
            .unwrap_or("GET")
            .to_ascii_uppercase();
        let method = Method::from_bytes(method_str.as_bytes()).map_err(|_| {
            self.host_egress_error = Some(EgressError::PolicyDenied("invalid HTTP method".into()));
            wasmi::Error::new("invalid HTTP method")
        })?;

        let mut headers = BTreeMap::new();
        if let Some(obj) = req_json.get("headers").and_then(Value::as_object) {
            for (k, v) in obj {
                if let Some(vs) = v.as_str() {
                    headers.insert(k.clone(), vs.to_string());
                }
            }
        }

        let egress_req = EgressRequest {
            method,
            url,
            headers,
            body: req_body,
            max_response_bytes: self.limits.max_http_response_bytes,
            timeout: remaining,
        };

        match self.transport.execute(egress_req) {
            Ok(resp) => {
                self.last_http_status = resp.status as i32;
                self.last_http_headers =
                    serde_json::to_vec(&resp.headers).unwrap_or_else(|_| b"{}".to_vec());
                self.alloc_bytes(resp.body)
            }
            Err(err) => {
                self.host_egress_error = Some(err);
                Err(wasmi::Error::new("host egress error"))
            }
        }
    }
}

/// Shared `wasmi` engine configured for deterministic fuel metering.
pub fn new_engine() -> Engine {
    let mut cfg = Config::default();
    cfg.consume_fuel(true);
    Engine::new(&cfg)
}

fn build_linker(engine: &Engine) -> Linker<ExtismState> {
    let mut linker = Linker::new(engine);
    let m = "extism:host/env";

    linker
        .func_wrap(m, "alloc", |mut c: Caller<'_, ExtismState>, len: u64| {
            c.data_mut().alloc(len)
        })
        .unwrap();
    linker
        .func_wrap(m, "free", |mut c: Caller<'_, ExtismState>, off: u64| {
            c.data_mut().free(off);
        })
        .unwrap();
    linker
        .func_wrap(
            m,
            "length",
            |mut c: Caller<'_, ExtismState>, off: u64| -> u64 {
                c.data_mut()
                    .get_block(off)
                    .map(|b| b.len() as u64)
                    .unwrap_or(0)
            },
        )
        .unwrap();
    linker
        .func_wrap(
            m,
            "length_unsafe",
            |mut c: Caller<'_, ExtismState>, off: u64| -> u64 {
                c.data_mut()
                    .get_block(off)
                    .map(|b| b.len() as u64)
                    .unwrap_or(0)
            },
        )
        .unwrap();
    linker
        .func_wrap(
            m,
            "load_u8",
            |mut c: Caller<'_, ExtismState>, off: u64| -> u32 {
                let st = c.data_mut();
                st.find_block_idx(off)
                    .map(|i| {
                        let (base, buf) = &st.blocks[i];
                        buf[(off - *base) as usize] as u32
                    })
                    .unwrap_or(0)
            },
        )
        .unwrap();
    linker
        .func_wrap(
            m,
            "load_u64",
            |mut c: Caller<'_, ExtismState>, off: u64| -> u64 {
                let st = c.data_mut();
                st.find_block_idx(off)
                    .and_then(|i| {
                        let (base, buf) = &st.blocks[i];
                        let rel = (off - *base) as usize;
                        buf.get(rel..rel + 8)
                            .and_then(|s| s.try_into().ok())
                            .map(u64::from_le_bytes)
                    })
                    .unwrap_or(0)
            },
        )
        .unwrap();
    linker
        .func_wrap(
            m,
            "store_u8",
            |mut c: Caller<'_, ExtismState>, off: u64, val: u32| {
                let st = c.data_mut();
                if let Some(i) = st.find_block_idx(off) {
                    let (base, buf) = &mut st.blocks[i];
                    buf[(off - *base) as usize] = val as u8;
                }
            },
        )
        .unwrap();
    linker
        .func_wrap(
            m,
            "store_u64",
            |mut c: Caller<'_, ExtismState>, off: u64, val: u64| {
                let st = c.data_mut();
                if let Some(i) = st.find_block_idx(off) {
                    let (base, buf) = &mut st.blocks[i];
                    let rel = (off - *base) as usize;
                    if let Some(slice) = buf.get_mut(rel..rel + 8) {
                        slice.copy_from_slice(&val.to_le_bytes());
                    }
                }
            },
        )
        .unwrap();
    linker
        .func_wrap(m, "input_length", |c: Caller<'_, ExtismState>| -> u64 {
            c.data().input.len() as u64
        })
        .unwrap();
    linker
        .func_wrap(
            m,
            "input_load_u8",
            |c: Caller<'_, ExtismState>, off: u64| -> u32 {
                u32::from(
                    c.data()
                        .input_bytes(off)
                        .map(u8::from_le_bytes)
                        .unwrap_or(0),
                )
            },
        )
        .unwrap();
    linker
        .func_wrap(
            m,
            "input_load_u64",
            |c: Caller<'_, ExtismState>, off: u64| -> u64 {
                c.data()
                    .input_bytes(off)
                    .map(u64::from_le_bytes)
                    .unwrap_or(0)
            },
        )
        .unwrap();
    linker
        .func_wrap(
            m,
            "output_set",
            |mut c: Caller<'_, ExtismState>, off: u64, len: u64| {
                let st = c.data_mut();
                st.output_offset = off;
                st.output_len = len;
            },
        )
        .unwrap();
    linker
        .func_wrap(
            m,
            "error_set",
            |mut c: Caller<'_, ExtismState>, off: u64| {
                c.data_mut().error_offset = off;
            },
        )
        .unwrap();
    linker
        .func_wrap(
            m,
            "var_get",
            |mut c: Caller<'_, ExtismState>, key_off: u64| -> Result<u64, wasmi::Error> {
                let st = c.data_mut();
                let key = st
                    .get_block(key_off)
                    .map(|b| String::from_utf8_lossy(b).into_owned())
                    .unwrap_or_default();
                if let Some(val) = st.vars.get(&key).cloned() {
                    st.alloc_bytes(val)
                } else {
                    Ok(0)
                }
            },
        )
        .unwrap();
    linker
        .func_wrap(
            m,
            "var_set",
            |mut c: Caller<'_, ExtismState>,
             key_off: u64,
             val_off: u64|
             -> Result<(), wasmi::Error> {
                let st = c.data_mut();
                let key = st
                    .get_block(key_off)
                    .map(|b| String::from_utf8_lossy(b).into_owned())
                    .unwrap_or_default();
                if val_off == 0 {
                    if let Some(old) = st.vars.remove(&key) {
                        st.vars_bytes = st.vars_bytes.saturating_sub(key.len() + old.len());
                    }
                    return Ok(());
                }
                let val = st.get_block(val_off).unwrap_or(&[]).to_vec();
                let old_len = st.vars.get(&key).map(|v| key.len() + v.len()).unwrap_or(0);
                let new_total = st
                    .vars_bytes
                    .saturating_sub(old_len)
                    .saturating_add(key.len() + val.len());
                if new_total > st.limits.max_var_bytes {
                    st.budget_trapped = true;
                    return Err(wasmi::Error::new("extism var quota exceeded"));
                }
                st.vars_bytes = new_total;
                st.vars.insert(key, val);
                Ok(())
            },
        )
        .unwrap();
    linker
        .func_wrap(
            m,
            "http_request",
            |mut c: Caller<'_, ExtismState>, req_off: u64, body_off: u64| {
                c.data_mut().handle_http(req_off, body_off)
            },
        )
        .unwrap();
    linker
        .func_wrap(m, "http_status_code", |c: Caller<'_, ExtismState>| -> i32 {
            c.data().last_http_status
        })
        .unwrap();
    linker
        .func_wrap(
            m,
            "http_headers",
            |mut c: Caller<'_, ExtismState>| -> Result<u64, wasmi::Error> {
                let h = c.data().last_http_headers.clone();
                c.data_mut().alloc_bytes(h)
            },
        )
        .unwrap();
    // Guest logs are intentionally discarded (`CONTRACT.md` §2).
    for log_fn in [
        "log_warn",
        "log_info",
        "log_debug",
        "log_error",
        "log_trace",
    ] {
        linker
            .func_wrap(m, log_fn, |_: Caller<'_, ExtismState>, _off: u64| {})
            .unwrap();
    }

    linker
}

/// One isolated, single-threaded Wasm plugin instance (owns its `wasmi::Store` + `vars`).
pub struct PluginInstance {
    store: Store<ExtismState>,
    invoke_fn: TypedFunc<(), i32>,
    limits: Limits,
}

impl PluginInstance {
    pub fn instantiate(
        engine: &Engine,
        module: &Module,
        limits: Limits,
    ) -> Result<Self, HostError> {
        let linker = build_linker(engine);
        let mut store = Store::new(engine, ExtismState::new(limits, Arc::new(DenyAllTransport)));
        store.limiter(|state| &mut state.store_limits);
        store
            .set_fuel(limits.default_fuel)
            .map_err(|e| HostError::Trap(format!("fuel init failed: {e}")))?;
        let instance = linker
            .instantiate_and_start(&mut store, module)
            .map_err(|e| HostError::Trap(format!("instantiation failed: {e}")))?;
        let invoke_fn = instance
            .get_typed_func::<(), i32>(&store, "vehicoule_invoke")
            .map_err(|e| HostError::Preflight(format!("missing vehicoule_invoke: {e}")))?;
        Ok(Self {
            store,
            invoke_fn,
            limits,
        })
    }

    /// Invokes `vehicoule_invoke` with raw UTF-8 JSON input under a fuel + wall-clock budget.
    pub fn invoke_raw(
        &mut self,
        input_json: &[u8],
        timeout: Duration,
        transport: Arc<dyn HttpTransport>,
    ) -> Result<Vec<u8>, HostError> {
        let deadline = Instant::now() + timeout;
        self.store
            .set_fuel(self.limits.default_fuel)
            .map_err(|e| HostError::Trap(format!("fuel reset failed: {e}")))?;
        self.store
            .data_mut()
            .reset_call(input_json.to_vec(), deadline, transport);

        match self.invoke_fn.call(&mut self.store, ()) {
            Ok(0) => Ok(self.store.data_mut().output_bytes()),
            Ok(code) => Err(HostError::Trap(format!(
                "non-zero Extism exit code: {code}"
            ))),
            Err(err) => {
                if let Some(egress_err) = self.store.data_mut().host_egress_error.take() {
                    return Err(HostError::from_egress(egress_err));
                }
                if err.as_trap_code() == Some(wasmi::TrapCode::OutOfFuel) {
                    return Err(HostError::Timeout);
                }
                if self.store.data().budget_trapped {
                    return Err(HostError::Trap(format!("kernel budget exceeded: {err}")));
                }
                Err(HostError::Trap(err.to_string()))
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use wasmi::{Memory, MemoryType, Ref, RefType, Table, TableType};

    use super::*;
    use crate::preflight;

    #[test]
    fn plugin_store_enforces_memory_and_table_caps() {
        // (module (table 1 2 funcref) (memory 1)
        //   (func (export "vehicoule_invoke") (result i32) i32.const 0))
        let wasm = b"\0asm\x01\0\0\0\x01\x05\x01\x60\0\x01\x7f\x03\x02\x01\0\
            \x04\x05\x01\x70\x01\x01\x02\x05\x03\x01\0\x01\
            \x07\x14\x01\x10vehicoule_invoke\0\0\
            \x0a\x06\x01\x04\0\x41\0\x0b";
        let limits = Limits {
            max_memory_pages: 2,
            max_table_elements: 2,
            ..Limits::default()
        };
        let stricter_table_limit = Limits {
            max_table_elements: 1,
            ..limits
        };
        assert!(matches!(
            preflight(wasm, &[], &stricter_table_limit),
            Err(HostError::Preflight(_))
        ));
        preflight(wasm, &[], &limits).unwrap();
        let engine = new_engine();
        let module = Module::new(&engine, wasm).unwrap();
        let no_memory_limits = Limits {
            max_memory_pages: 0,
            ..limits
        };
        let no_table_limits = Limits {
            max_table_elements: 0,
            ..limits
        };
        for limits in [no_memory_limits, no_table_limits] {
            assert!(matches!(
                PluginInstance::instantiate(&engine, &module, limits),
                Err(HostError::Trap(_))
            ));
        }
        let mut plugin = PluginInstance::instantiate(&engine, &module, limits).unwrap();

        let memory = Memory::new(&mut plugin.store, MemoryType::new(1, None)).unwrap();
        assert_eq!(memory.grow(&mut plugin.store, 1).unwrap(), 1);
        assert!(memory.grow(&mut plugin.store, 1).is_err());

        let null = Ref::null(RefType::Func);
        let table = Table::new(
            &mut plugin.store,
            TableType::new(RefType::Func, 1, None),
            null,
        )
        .unwrap();
        assert_eq!(table.grow(&mut plugin.store, 1, null).unwrap(), 1);
        assert!(table.grow(&mut plugin.store, 1, null).is_err());
    }

    #[test]
    fn host_io_respects_buffer_bounds() {
        let limits = Limits {
            max_alloc_bytes: 8,
            ..Limits::default()
        };
        let mut state = ExtismState::new(limits, Arc::new(DenyAllTransport));
        state.input = b"12345678".to_vec();
        assert_eq!(state.input_bytes(0), Some(*b"12345678"));
        assert_eq!(state.input_bytes(7), Some(*b"8"));
        assert_eq!(state.input_bytes::<8>(1), None);
        assert_eq!(state.input_bytes::<1>(u64::MAX), None);

        state.output_offset = state.alloc_bytes(b"result".to_vec()).unwrap();
        state.output_len = u64::MAX;
        assert_eq!(state.output_bytes(), b"result");
        assert!(state.alloc(2).is_ok());
        assert!(state.alloc(1).is_err());
        assert!(state.budget_trapped);
    }
}
