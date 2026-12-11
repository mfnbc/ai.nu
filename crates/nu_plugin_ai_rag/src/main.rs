//! ai.nu's vector store (from nu-agent's nu_plugin_rag, github.com/mfnbc/nu-agent): Nushell does the I/O and the
//! embedding calls (ai-embed-batch); this plugin keeps the vectors in a SQLite file of their own and scores them, so a
//! search never ships thousands of 1024-float lists through the pipeline.
//!
//! Store: one table, `chunk (id TEXT PRIMARY KEY, source TEXT, title TEXT, text TEXT, vector BLOB)`, the vector as
//! little-endian f32.

use nu_plugin::{serve_plugin, EngineInterface, EvaluatedCall, MsgPackSerializer, Plugin, PluginCommand, SimplePluginCommand};
use nu_protocol::{record, Category, LabeledError, Signature, Span, SyntaxShape, Type, Value};

struct RagPlugin;

impl Plugin for RagPlugin {
    fn version(&self) -> String { env!("CARGO_PKG_VERSION").into() }
    fn commands(&self) -> Vec<Box<dyn PluginCommand<Plugin = Self>>> { vec![Box::new(Store), Box::new(Search), Box::new(Sources), Box::new(Prune), Box::new(Shred)] }
}

fn err(msg: impl ToString) -> LabeledError { LabeledError::new(msg.to_string()) }

fn open(path: &str) -> Result<rusqlite::Connection, LabeledError> {
    let c = rusqlite::Connection::open(path).map_err(err)?;
    c.execute_batch("CREATE TABLE IF NOT EXISTS chunk (id TEXT PRIMARY KEY, source TEXT NOT NULL, title TEXT NOT NULL, \
                     text TEXT NOT NULL, vector BLOB NOT NULL);").map_err(err)?;
    Ok(c)
}

fn floats(v: &Value) -> Result<Vec<f32>, LabeledError> {
    v.as_list().map_err(err)?.iter().map(|x| match x {
        Value::Float { val, .. } => Ok(*val as f32),
        Value::Int { val, .. } => Ok(*val as f32),
        _ => Err(err("a vector holds numbers only")),
    }).collect()
}

fn text_of(r: &nu_protocol::Record, k: &str) -> String {
    r.get(k).and_then(|v| v.coerce_string().ok()).unwrap_or_default()
}

struct Store;

impl SimplePluginCommand for Store {
    type Plugin = RagPlugin;
    fn name(&self) -> &str { "rag store" }
    fn description(&self) -> &str {
        "Write chunks with their embeddings into a vector store (insert or replace by id); returns how many were written."
    }
    fn signature(&self) -> Signature {
        Signature::build("rag store")
            .input_output_type(Type::List(Box::new(Type::Any)), Type::Int)
            .required_named("store", SyntaxShape::Filepath, "the store's SQLite file (created if absent)", None)
            .category(Category::Database)
    }
    fn run(&self, _: &RagPlugin, _: &EngineInterface, call: &EvaluatedCall, input: &Value) -> Result<Value, LabeledError> {
        let path: String = call.get_flag("store")?.ok_or_else(|| err("--store is required"))?;
        let mut c = open(&path)?;
        let tx = c.transaction().map_err(err)?;
        let mut n = 0i64;
        {
            let mut st = tx.prepare("INSERT OR REPLACE INTO chunk (id, source, title, text, vector) VALUES (?1, ?2, ?3, ?4, ?5)").map_err(err)?;
            for row in input.as_list().map_err(err)? {
                let r = row.as_record().map_err(err)?;
                let v = floats(r.get("embedding").ok_or_else(|| err("each chunk needs an `embedding`"))?)?;
                let blob: Vec<u8> = v.iter().flat_map(|f| f.to_le_bytes()).collect();
                st.execute(rusqlite::params![text_of(r, "id"), text_of(r, "source"), text_of(r, "title"), text_of(r, "text"), blob]).map_err(err)?;
                n += 1;
            }
        }
        tx.commit().map_err(err)?;
        Ok(Value::int(n, call.head))
    }
}

struct Search;

impl SimplePluginCommand for Search {
    type Plugin = RagPlugin;
    fn name(&self) -> &str { "rag search" }
    fn description(&self) -> &str {
        "The k chunks of a vector store nearest a query vector by cosine similarity, best first, each with its score."
    }
    fn signature(&self) -> Signature {
        Signature::build("rag search")
            .input_output_type(Type::Nothing, Type::table())
            .required_named("store", SyntaxShape::Filepath, "the store's SQLite file", None)
            .required_named("query", SyntaxShape::List(Box::new(SyntaxShape::Number)), "the query's embedding", None)
            .named("k", SyntaxShape::Int, "how many to return (default 5)", None)
            .named("source", SyntaxShape::String, "only chunks whose source contains this text", None)
            .category(Category::Database)
    }
    fn run(&self, _: &RagPlugin, _: &EngineInterface, call: &EvaluatedCall, _input: &Value) -> Result<Value, LabeledError> {
        let path: String = call.get_flag("store")?.ok_or_else(|| err("--store is required"))?;
        if !std::path::Path::new(&path).exists() { return Err(err(format!("no store at {path}"))); }
        let q = floats(&call.get_flag::<Value>("query")?.ok_or_else(|| err("--query is required"))?)?;
        let k: i64 = call.get_flag("k")?.unwrap_or(5);
        let only: Option<String> = call.get_flag("source")?;
        let qn = q.iter().map(|x| x * x).sum::<f32>().sqrt();
        let c = open(&path)?;
        let mut st = c.prepare("SELECT id, source, title, text, vector FROM chunk").map_err(err)?;
        let mut rows = st.query([]).map_err(err)?;
        let mut hits: Vec<(f32, String, String, String, String)> = Vec::new();
        while let Some(r) = rows.next().map_err(err)? {
            let source: String = r.get(1).map_err(err)?;
            if let Some(o) = &only { if !source.contains(o.as_str()) { continue; } }
            let blob: Vec<u8> = r.get(4).map_err(err)?;
            if blob.len() != q.len() * 4 { continue; }
            let (mut dot, mut vn) = (0f32, 0f32);
            for (i, b) in blob.chunks_exact(4).enumerate() {
                let x = f32::from_le_bytes([b[0], b[1], b[2], b[3]]);
                dot += x * q[i];
                vn += x * x;
            }
            let s = if vn > 0.0 && qn > 0.0 { dot / (vn.sqrt() * qn) } else { 0.0 };
            hits.push((s, r.get(0).map_err(err)?, source, r.get(2).map_err(err)?, r.get(3).map_err(err)?));
        }
        hits.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(std::cmp::Ordering::Equal));
        let span: Span = call.head;
        let out = hits.into_iter().take(k.max(0) as usize).map(|(s, id, source, title, text)| Value::record(record! {
            "score" => Value::float(s as f64, span), "id" => Value::string(id, span), "source" => Value::string(source, span),
            "title" => Value::string(title, span), "text" => Value::string(text, span),
        }, span)).collect();
        Ok(Value::list(out, span))
    }
}

struct Sources;

impl SimplePluginCommand for Sources {
    type Plugin = RagPlugin;
    fn name(&self) -> &str { "rag sources" }
    fn description(&self) -> &str {
        "The distinct sources of a vector store with how many chunks each has, sorted by source."
    }
    fn signature(&self) -> Signature {
        Signature::build("rag sources")
            .input_output_type(Type::Nothing, Type::table())
            .required_named("store", SyntaxShape::Filepath, "the store's SQLite file", None)
            .named("like", SyntaxShape::String, "only sources containing this text", None)
            .category(Category::Database)
    }
    fn run(&self, _: &RagPlugin, _: &EngineInterface, call: &EvaluatedCall, _input: &Value) -> Result<Value, LabeledError> {
        let store: Value = call.get_flag("store")?.ok_or_else(|| err("--store is required"))?;
        let path: String = store.coerce_string().map_err(err)?;
        // never open() an absent file: that would create an empty store and answer with an empty table
        if !std::path::Path::new(&path).exists() {
            return Err(err(format!("no store at {path}")).with_label("no such store", store.span()));
        }
        let like: Option<String> = call.get_flag("like")?;
        let c = open(&path)?;
        let span: Span = call.head;
        // instr(), not LIKE: a literal substring, no wildcards and no case folding; the filter is a bound parameter,
        // never formatted into the SQL, and NULL means "no filter"
        let sql = "SELECT source, COUNT(*) FROM chunk WHERE ?1 IS NULL OR instr(source, ?1) > 0 GROUP BY source ORDER BY source";
        let mut st = c.prepare(sql).map_err(err)?;
        let mut rows = st.query(rusqlite::params![like.as_deref()]).map_err(err)?;
        let mut out = Vec::new();
        while let Some(r) = rows.next().map_err(err)? {
            let source: String = r.get(0).map_err(err)?;
            let passages: i64 = r.get(1).map_err(err)?;
            out.push(Value::record(record! {
                "source" => Value::string(source, span),
                "passages" => Value::int(passages, span),
            }, span));
        }
        Ok(Value::list(out, span))
    }
}

struct Prune;

impl SimplePluginCommand for Prune {
    type Plugin = RagPlugin;
    fn name(&self) -> &str { "rag prune" }
    fn description(&self) -> &str { "Delete the chunks of a vector store whose ids are not in the list piped in; returns how many were deleted." }
    fn signature(&self) -> Signature {
        Signature::build("rag prune")
            .input_output_type(Type::List(Box::new(Type::String)), Type::Int)
            .required_named("store", SyntaxShape::Filepath, "the store's SQLite file", None)
            .category(Category::Database)
    }
    fn run(&self, _: &RagPlugin, _: &EngineInterface, call: &EvaluatedCall, input: &Value) -> Result<Value, LabeledError> {
        let path: String = call.get_flag("store")?.ok_or_else(|| err("--store is required"))?;
        let keep: std::collections::HashSet<String> = input.as_list().map_err(err)?.iter().filter_map(|v| v.coerce_string().ok()).collect();
        let mut c = open(&path)?;
        let ids: Vec<String> = { let mut st = c.prepare("SELECT id FROM chunk").map_err(err)?;
            let r = st.query_map([], |r| r.get::<_, String>(0)).map_err(err)?.filter_map(Result::ok).collect(); r };
        let tx = c.transaction().map_err(err)?;
        let mut n = 0i64;
        for id in ids.iter().filter(|i| !keep.contains(*i)) { n += tx.execute("DELETE FROM chunk WHERE id = ?1", [id]).map_err(err)? as i64; }
        tx.commit().map_err(err)?;
        Ok(Value::int(n, call.head))
    }
}

// rag shred, from nu-agent's (github.com/mfnbc/nu-agent): passages sized in the embedding model's own tokens (default
// 480, overlap 50, as tuned there) by text-splitter. Here the Markdown splitter works on the raw text, so a code
// block keeps its fences and lines, and each passage carries the heading path it starts under.

fn tokenizer(path: &str) -> Result<tokenizers::Tokenizer, LabeledError> {
    use std::sync::{Mutex, OnceLock};
    static CACHE: OnceLock<Mutex<std::collections::HashMap<String, tokenizers::Tokenizer>>> = OnceLock::new();
    let mut m = CACHE.get_or_init(|| Mutex::new(Default::default())).lock().map_err(|_| err("tokenizer cache poisoned"))?;
    if let Some(t) = m.get(path) { return Ok(t.clone()); }
    let t = tokenizers::Tokenizer::from_file(path).map_err(|e| err(format!("loading tokenizer {path}: {e}")))?;
    m.insert(path.to_string(), t.clone());
    Ok(t)
}

/// The headings of a Markdown text with their byte offsets (fenced code skipped): (offset, level, text).
fn headings(md: &str) -> Vec<(usize, usize, String)> {
    let mut out = Vec::new();
    let (mut off, mut fence) = (0usize, false);
    for line in md.split_inclusive('\n') {
        let t = line.trim_end();
        if t.trim_start().starts_with("```") || t.trim_start().starts_with("~~~") { fence = !fence; }
        else if !fence {
            let level = t.chars().take_while(|c| *c == '#').count();
            if (1..=6).contains(&level) && t[level..].starts_with(' ') { out.push((off, level, t[level..].trim().to_string())); }
        }
        off += line.len();
    }
    out
}

/// The heading path at a byte offset: the last heading of each level above it.
fn heading_path(heads: &[(usize, usize, String)], at: usize) -> Vec<String> {
    let mut path: Vec<(usize, String)> = Vec::new();
    for (o, l, t) in heads.iter().take_while(|h| h.0 <= at) {
        let _ = o;
        while path.last().is_some_and(|p| p.0 >= *l) { path.pop(); }
        path.push((*l, t.clone()));
    }
    path.into_iter().map(|p| p.1).collect()
}

struct Shred;

impl SimplePluginCommand for Shred {
    type Plugin = RagPlugin;
    fn name(&self) -> &str { "rag shred" }
    fn description(&self) -> &str {
        "Cut Markdown (or plain text) into passages sized in an embedding model's tokens, at Markdown's own boundaries; each {title, text}, the title the heading path the passage starts under."
    }
    fn signature(&self) -> Signature {
        Signature::build("rag shred")
            .input_output_type(Type::String, Type::table())
            .required_named("tokenizer", SyntaxShape::Filepath, "the embedding model's tokenizer.json", None)
            .named("max-tokens", SyntaxShape::Int, "tokens per passage at most, its title included (default 480)", None)
            .named("overlap", SyntaxShape::Int, "tokens shared by neighbouring passages (default 50)", None)
            .named("title", SyntaxShape::String, "put before every heading path (the document's place)", None)
            .category(Category::Strings)
    }
    fn run(&self, _: &RagPlugin, _: &EngineInterface, call: &EvaluatedCall, input: &Value) -> Result<Value, LabeledError> {
        use text_splitter::{ChunkConfig, MarkdownSplitter};
        let path: String = call.get_flag("tokenizer")?.ok_or_else(|| err("--tokenizer is required"))?;
        let max: i64 = call.get_flag("max-tokens")?.unwrap_or(480);
        let overlap: i64 = call.get_flag("overlap")?.unwrap_or(50);
        let prefix: Option<String> = call.get_flag("title")?;
        let md = input.coerce_str().map_err(err)?;
        let tok = tokenizer(&path)?;
        let heads = headings(&md);
        // room for the title the passage is embedded with ("<title>\n<text>"): the longest heading path in this text
        let longest = std::iter::once(String::new()).chain(heads.iter().map(|h| h.0).map(|at| {
            let mut t: Vec<String> = prefix.iter().filter(|p| !p.is_empty()).cloned().collect();
            t.extend(heading_path(&heads, at)); t.join(" › ") })).max_by_key(|t| t.len()).unwrap_or_default();
        let title_tokens = tok.encode(format!("{}{}\n", prefix.clone().unwrap_or_default(), longest), false).map(|e| e.len()).unwrap_or(0);
        let capacity = (max as usize).saturating_sub(title_tokens + 2).max(32);
        let cfg = ChunkConfig::new(capacity).with_sizer(tok)
            .with_overlap(overlap.max(0) as usize).map_err(|e| err(format!("overlap: {e}")))?;
        let span = call.head;
        let out = MarkdownSplitter::new(cfg).chunk_indices(&md).map(|(at, text)| {
            let mut t: Vec<String> = prefix.iter().filter(|p| !p.is_empty()).cloned().collect();
            t.extend(heading_path(&heads, at));
            Value::record(record! { "title" => Value::string(t.join(" › "), span), "text" => Value::string(text.trim(), span) }, span)
        }).collect();
        Ok(Value::list(out, span))
    }
}

fn main() { serve_plugin(&RagPlugin, MsgPackSerializer) }
