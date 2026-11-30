//! Optional cache of bytecode compiled locally from successfully loaded CJS.
use crate::AsyncHostRuntime;
use rquickjs::{Context, Ctx, Function, Runtime, Value, qjs};
use sha2::{Digest, Sha256};
use std::{
    collections::HashSet,
    ffi::{CStr, CString},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};
use tokio::{
    fs,
    io::{AsyncReadExt, AsyncWriteExt},
    sync::Semaphore,
};

type DigestBytes = [u8; 32];
const CACHE_FORMAT: &[u8] = b"breeze-quickjs-bytecode-v1";
const ENGINE_REVISION: &[u8] = b"e26cb76ba763f398cd3187c8bd1b508b23af3816";
const HEADER_LEN: usize = 64;
const MAX_BYTECODE: usize = 16 * 1024 * 1024;
const MAX_ENTRIES: usize = 64;
const MAX_CACHE_BYTES: u64 = 128 * 1024 * 1024;

pub(crate) enum CachedBundleError {
    InvalidCache,
    Script(String),
}

pub struct BundleBytecodeCache {
    directory: PathBuf,
    build_revision: String,
    compiling: Arc<Mutex<HashSet<DigestBytes>>>,
    compiler: Arc<Semaphore>,
}

impl BundleBytecodeCache {
    pub fn new(directory: PathBuf, build_revision: String) -> Self {
        Self {
            directory,
            build_revision,
            compiling: Arc::new(Mutex::new(HashSet::new())),
            compiler: Arc::new(Semaphore::new(1)),
        }
    }

    fn key(&self, name: &str, source: &str) -> DigestBytes {
        let version = unsafe { CStr::from_ptr(qjs::JS_GetVersion()) };
        let bytecode_version = unsafe { qjs::JS_GetBytecodeVersion() };
        let mut key = Sha256::new();
        for part in [
            CACHE_FORMAT,
            ENGINE_REVISION,
            version.to_bytes(),
            &bytecode_version.to_le_bytes(),
            self.build_revision.as_bytes(),
            name.as_bytes(),
            source.as_bytes(),
        ] {
            key.update(part.len().to_le_bytes());
            key.update(part);
        }
        key.finalize().into()
    }

    fn entry(&self, key: &DigestBytes) -> PathBuf {
        self.directory.join(format!(
            "{:x}.bc",
            sha2::digest::Output::<Sha256>::from(*key)
        ))
    }

    pub async fn load_bundle(
        &self,
        runtime: &AsyncHostRuntime,
        name: &str,
        source: &str,
    ) -> Result<bool, String> {
        let key = self.key(name, source);
        let file = self.entry(&key);
        if let Some(bytes) = read_entry(&file, key).await {
            match runtime.load_cached_bundle(name, source, bytes).await {
                Ok(()) => return Ok(true),
                // The compiled wrapper loaded correctly. Do not execute the
                // same plugin twice if its top-level function itself throws.
                Err(CachedBundleError::Script(error)) => return Err(error),
                Err(CachedBundleError::InvalidCache) => {
                    let _ = fs::remove_file(&file).await;
                }
            }
        }

        runtime.bundle_load(name, source).await?;
        self.schedule_compile(key, file, name, source);
        Ok(false)
    }

    fn schedule_compile(&self, key: DigestBytes, file: PathBuf, name: &str, source: &str) {
        {
            let mut pending = self.compiling.lock().unwrap();
            if pending.len() >= 24 || !pending.insert(key) {
                return;
            }
        }
        let compiler = Arc::clone(&self.compiler);
        let pending = Arc::clone(&self.compiling);
        let name = name.to_owned();
        let source = source.to_owned();
        tokio::spawn(async move {
            if let Ok(_permit) = compiler.acquire().await {
                let compile = tokio::task::spawn_blocking(move || compile_bundle(&name, &source));
                if let Ok(Ok(bytes)) = compile.await
                    && bytes.len() <= MAX_BYTECODE
                    && write_entry(&file, key, bytes).await.is_ok()
                    && let Some(directory) = file.parent()
                {
                    prune_cache(directory).await;
                }
            }
            pending.lock().unwrap().remove(&key);
        });
    }
}

async fn read_entry(file: &Path, key: DigestBytes) -> Option<Vec<u8>> {
    let metadata = fs::symlink_metadata(file).await.ok()?;
    if !metadata.is_file() || metadata.len() > (HEADER_LEN + MAX_BYTECODE) as u64 {
        return None;
    }
    let mut input = fs::File::open(file)
        .await
        .ok()?
        .take((metadata.len() + 1).min((HEADER_LEN + MAX_BYTECODE + 1) as u64));
    let mut entry = Vec::with_capacity(metadata.len() as usize);
    input.read_to_end(&mut entry).await.ok()?;
    if entry.len() <= HEADER_LEN || entry.len() > HEADER_LEN + MAX_BYTECODE {
        return None;
    }
    let (header, bytecode) = entry.split_at(HEADER_LEN);
    let integrity: DigestBytes = Sha256::digest(bytecode).into();
    if header[..32] != key || header[32..] != integrity {
        return None;
    }
    Some(entry.split_off(HEADER_LEN))
}

async fn write_entry(file: &Path, key: DigestBytes, bytes: Vec<u8>) -> std::io::Result<()> {
    let temp = file.with_extension(format!("{}.part", uuid::Uuid::new_v4()));
    let result = async {
        fs::create_dir_all(file.parent().expect("cache entry has parent")).await?;
        let mut output = fs::File::create_new(&temp).await?;
        let integrity = Sha256::digest(&bytes);
        output.write_all(&key).await?;
        output.write_all(&integrity).await?;
        output.write_all(&bytes).await?;
        output.sync_data().await?;
        drop(output);
        fs::rename(&temp, file).await
    }
    .await;
    if result.is_err() {
        let _ = fs::remove_file(&temp).await;
    }
    result
}

async fn prune_cache(directory: &Path) {
    let Ok(mut files) = fs::read_dir(directory).await else {
        return;
    };
    let mut entries = Vec::new();
    while let Ok(Some(file)) = files.next_entry().await {
        let path = file.path();
        let Some(stem) = path.file_stem().and_then(|value| value.to_str()) else {
            continue;
        };
        if path.extension().and_then(|value| value.to_str()) == Some("bc")
            && stem.len() == 64
            && stem.bytes().all(|byte| byte.is_ascii_hexdigit())
            && let Ok(metadata) = file.metadata().await
            && let Ok(modified) = metadata.modified()
        {
            entries.push((modified, metadata.len(), path));
        } else if path.extension().and_then(|value| value.to_str()) == Some("part")
            && stem.len() > 64
            && stem.as_bytes()[..64].iter().all(u8::is_ascii_hexdigit)
            && let Ok(metadata) = file.metadata().await
            && let Ok(modified) = metadata.modified()
            && modified.elapsed().is_ok_and(|age| age.as_secs() > 86_400)
        {
            let _ = fs::remove_file(path).await;
        }
    }
    entries.sort_unstable_by(|a, b| b.0.cmp(&a.0));
    let mut retained_bytes = 0;
    for (index, (_, size, path)) in entries.into_iter().enumerate() {
        if index >= MAX_ENTRIES || retained_bytes + size > MAX_CACHE_BYTES {
            let _ = fs::remove_file(path).await;
        } else {
            retained_bytes += size;
        }
    }
}

fn compile_bundle(name: &str, source: &str) -> Result<Vec<u8>, String> {
    // Only previously accepted CommonJS source can enter this compiler. Use
    // the same arguments and source name as the normal new Function path.
    let name: String = name
        .chars()
        .take(120)
        .map(|ch| {
            if ch.is_ascii_alphanumeric() || matches!(ch, '.' | '_' | '-') {
                ch
            } else {
                '_'
            }
        })
        .collect();
    let filename = CString::new(format!("{name}.cjs")).map_err(|e| e.to_string())?;
    let wrapper = CString::new(format!(
        "(function (module, exports, require) {{{source}\n}})"
    ))
    .map_err(|e| e.to_string())?;
    let runtime = Runtime::new().map_err(|e| e.to_string())?;
    let context = Context::full(&runtime).map_err(|e| e.to_string())?;
    context.with(|ctx| {
        let ptr = ctx.as_raw().as_ptr();
        let compiled = unsafe {
            qjs::JS_Eval(
                ptr,
                wrapper.as_ptr(),
                wrapper.as_bytes().len() as qjs::size_t,
                filename.as_ptr(),
                (qjs::JS_EVAL_TYPE_GLOBAL | qjs::JS_EVAL_FLAG_COMPILE_ONLY) as i32,
            )
        };
        if unsafe { qjs::JS_IsException(compiled) } {
            return Err(engine_error(&ctx));
        }
        let compiled = unsafe { Value::from_raw(ctx.clone(), compiled) };
        let mut size = 0;
        let payload = unsafe {
            qjs::JS_WriteObject(
                ptr,
                &mut size,
                compiled.as_raw(),
                qjs::JS_WRITE_OBJ_BYTECODE as i32,
            )
        };
        if payload.is_null() {
            return Err(engine_error(&ctx));
        }
        let result = (size as usize <= MAX_BYTECODE)
            .then(|| unsafe { std::slice::from_raw_parts(payload, size as usize).to_vec() });
        unsafe { qjs::js_free(ptr, payload.cast()) };
        result.ok_or_else(|| "Plugin bytecode exceeds cache limit".into())
    })
}

pub(crate) fn read_compiled_wrapper<'js>(
    ctx: &Ctx<'js>,
    bytecode: &[u8],
) -> Result<Function<'js>, String> {
    let ptr = ctx.as_raw().as_ptr();
    let compiled = unsafe {
        qjs::JS_ReadObject(
            ptr,
            bytecode.as_ptr(),
            bytecode.len() as qjs::size_t,
            qjs::JS_READ_OBJ_BYTECODE as i32,
        )
    };
    if unsafe { qjs::JS_IsException(compiled) } {
        return Err(engine_error(ctx));
    }
    // JS_EvalFunction consumes the compiled value.
    let wrapper = unsafe { qjs::JS_EvalFunction(ptr, compiled) };
    if unsafe { qjs::JS_IsException(wrapper) } {
        return Err(engine_error(ctx));
    }
    Function::from_value(unsafe { Value::from_raw(ctx.clone(), wrapper) })
        .map_err(|e| e.to_string())
}

pub(crate) fn engine_error(ctx: &Ctx<'_>) -> String {
    ctx.catch()
        .as_exception()
        .and_then(|value| value.message())
        .unwrap_or_else(|| "QuickJS cache operation failed".into())
}
