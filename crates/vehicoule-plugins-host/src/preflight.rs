//! Strict Wasm binary preflight run before `wasmi::Module::new` (`CONTRACT.md` §2, `PLAN.md` §4).

use std::collections::BTreeSet;

use wasmparser::{ExternalKind, Parser, Payload, TypeRef, ValType, Validator, WasmFeatures};

use crate::HostError;

/// Resource bounds enforced during preflight and execution.
#[derive(Debug, Clone, Copy)]
pub struct Limits {
    pub max_module_bytes: usize,
    pub max_memory_pages: u64,
    pub max_table_elements: u64,
    pub max_functions: u32,
    pub max_globals: u32,
    pub max_data_segments: u32,
    pub max_element_segments: u32,
    pub max_alloc_bytes: usize,
    pub max_var_bytes: usize,
    pub max_http_calls: usize,
    pub max_http_request_bytes: usize,
    pub max_http_response_bytes: usize,
    pub default_fuel: u64,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            max_module_bytes: 8 * 1024 * 1024,
            max_memory_pages: 256, // 16 MiB
            max_table_elements: 16_384,
            max_functions: 16_384,
            max_globals: 1_024,
            max_data_segments: 4_096,
            max_element_segments: 1_024,
            max_alloc_bytes: 8 * 1024 * 1024,
            max_var_bytes: 256 * 1024,
            max_http_calls: 12,
            max_http_request_bytes: 512 * 1024,
            max_http_response_bytes: 2 * 1024 * 1024,
            default_fuel: 250_000_000,
        }
    }
}

/// Validates a Wasm binary against `CONTRACT.md` §2 before instantiation.
/// Rejects start sections, undeclared/non-Extism imports, WASI, SIMD/threads/GC/exceptions/
/// tail-calls, multi-memory, oversized memories/tables, and missing `vehicoule_invoke: () -> i32`.
pub fn preflight(
    wasm_bytes: &[u8],
    required_host_imports: &[String],
    limits: &Limits,
) -> Result<(), HostError> {
    if wasm_bytes.len() > limits.max_module_bytes {
        return Err(HostError::Preflight(format!(
            "module exceeds {} byte cap",
            limits.max_module_bytes
        )));
    }

    // Standard Wasm 1.0 MVP (incl. floats) + Rust wasm32-unknown-unknown extensions.
    // Explicitly excludes SIMD, threads, GC, exceptions, tail-calls, multi-memory, component model.
    let features = WasmFeatures::FLOATS
        | WasmFeatures::MUTABLE_GLOBAL
        | WasmFeatures::SATURATING_FLOAT_TO_INT
        | WasmFeatures::SIGN_EXTENSION
        | WasmFeatures::MULTI_VALUE
        | WasmFeatures::BULK_MEMORY
        | WasmFeatures::REFERENCE_TYPES;
    let mut validator = Validator::new_with_features(features);

    let allowed_imports: BTreeSet<&str> =
        required_host_imports.iter().map(String::as_str).collect();
    let mut func_types: Vec<(Vec<ValType>, Vec<ValType>)> = Vec::new();
    let mut import_func_type_indices: Vec<u32> = Vec::new();
    let mut defined_func_type_indices: Vec<u32> = Vec::new();
    let mut saw_invoke_export = false;
    let mut memory_count = 0u32;
    let mut table_count = 0u32;

    for payload in Parser::new(0).parse_all(wasm_bytes) {
        let payload = payload.map_err(|e| HostError::Preflight(format!("invalid wasm: {e}")))?;
        validator
            .payload(&payload)
            .map_err(|e| HostError::Preflight(format!("wasm validation failed: {e}")))?;

        match payload {
            Payload::StartSection { .. } => {
                return Err(HostError::Preflight("start section is forbidden".into()));
            }
            Payload::TypeSection(reader) => {
                for rec_group in reader {
                    let rec_group = rec_group
                        .map_err(|e| HostError::Preflight(format!("bad type section: {e}")))?;
                    for sub_ty in rec_group.into_types() {
                        if let wasmparser::CompositeInnerType::Func(f) = sub_ty.composite_type.inner
                        {
                            func_types.push((f.params().to_vec(), f.results().to_vec()));
                        } else {
                            return Err(HostError::Preflight("non-function type forbidden".into()));
                        }
                    }
                }
            }
            Payload::ImportSection(reader) => {
                for import in reader {
                    let import =
                        import.map_err(|e| HostError::Preflight(format!("bad import: {e}")))?;
                    if import.module != "extism:host/env" {
                        return Err(HostError::Preflight(format!(
                            "disallowed import module: {}",
                            import.module
                        )));
                    }
                    let full = format!("{}/{}", import.module, import.name);
                    if !allowed_imports.contains(full.as_str()) {
                        return Err(HostError::Preflight(format!(
                            "undeclared host import: {full}"
                        )));
                    }
                    match import.ty {
                        TypeRef::Func(type_idx) => import_func_type_indices.push(type_idx),
                        _ => {
                            return Err(HostError::Preflight(format!(
                                "non-function import forbidden: {full}"
                            )));
                        }
                    }
                }
            }
            Payload::FunctionSection(reader) => {
                for ty_idx in reader {
                    let ty_idx =
                        ty_idx.map_err(|e| HostError::Preflight(format!("bad function: {e}")))?;
                    defined_func_type_indices.push(ty_idx);
                }
                if defined_func_type_indices.len() as u32 > limits.max_functions {
                    return Err(HostError::Preflight("function count exceeds cap".into()));
                }
            }
            Payload::MemorySection(reader) => {
                for mem in reader {
                    let mem = mem.map_err(|e| HostError::Preflight(format!("bad memory: {e}")))?;
                    memory_count += 1;
                    if memory_count > 1 || mem.shared || mem.memory64 {
                        return Err(HostError::Preflight(
                            "only a single non-shared 32-bit memory is allowed".into(),
                        ));
                    }
                    if mem.initial > limits.max_memory_pages {
                        return Err(HostError::Preflight(format!(
                            "initial memory {} pages exceeds cap {}",
                            mem.initial, limits.max_memory_pages
                        )));
                    }
                    if let Some(max) = mem.maximum
                        && max > limits.max_memory_pages
                    {
                        return Err(HostError::Preflight(format!(
                            "max memory {} pages exceeds cap {}",
                            max, limits.max_memory_pages
                        )));
                    }
                }
            }
            Payload::TableSection(reader) => {
                for table in reader {
                    let table =
                        table.map_err(|e| HostError::Preflight(format!("bad table: {e}")))?;
                    table_count += 1;
                    if table_count > 1
                        || table.ty.initial > limits.max_table_elements
                        || table
                            .ty
                            .maximum
                            .is_some_and(|max| max > limits.max_table_elements)
                    {
                        return Err(HostError::Preflight("table exceeds preflight cap".into()));
                    }
                }
            }
            Payload::GlobalSection(reader) => {
                if reader.count() > limits.max_globals {
                    return Err(HostError::Preflight("global count exceeds cap".into()));
                }
            }
            Payload::DataSection(reader) => {
                if reader.count() > limits.max_data_segments {
                    return Err(HostError::Preflight(
                        "data segment count exceeds cap".into(),
                    ));
                }
            }
            Payload::ElementSection(reader) => {
                if reader.count() > limits.max_element_segments {
                    return Err(HostError::Preflight(
                        "element segment count exceeds cap".into(),
                    ));
                }
            }
            Payload::ExportSection(reader) => {
                for export in reader {
                    let export =
                        export.map_err(|e| HostError::Preflight(format!("bad export: {e}")))?;
                    if export.name == "vehicoule_invoke" && export.kind == ExternalKind::Func {
                        let idx = export.index as usize;
                        let import_len = import_func_type_indices.len();
                        let type_idx = if idx < import_len {
                            import_func_type_indices[idx]
                        } else {
                            *defined_func_type_indices
                                .get(idx - import_len)
                                .ok_or_else(|| {
                                    HostError::Preflight(
                                        "vehicoule_invoke index out of range".into(),
                                    )
                                })?
                        };
                        let (params, results) =
                            func_types.get(type_idx as usize).ok_or_else(|| {
                                HostError::Preflight("vehicoule_invoke type out of range".into())
                            })?;
                        if !params.is_empty() || results.as_slice() != [ValType::I32] {
                            return Err(HostError::Preflight(
                                "vehicoule_invoke must have signature () -> i32".into(),
                            ));
                        }
                        saw_invoke_export = true;
                    }
                }
            }
            _ => {}
        }
    }

    if !saw_invoke_export {
        return Err(HostError::Preflight(
            "missing required export vehicoule_invoke: () -> i32".into(),
        ));
    }
    Ok(())
}
