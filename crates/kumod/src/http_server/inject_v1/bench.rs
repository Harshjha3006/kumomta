use super::*;
use anyhow::ensure;
use kumo_dkim::canonicalization::Type;
use kumo_dkim::{DkimPrivateKey, ParsedEmail, Signer, SignerBuilder};
use kumo_template::PreparedContext;
use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

config::declare_event! {
static BENCH_HEADERS: Single("benchmark_headers", message: Message) -> ();
}
config::declare_event! {
static BENCH_SIGNING: Single("benchmark_signing", message: Message) -> ();
}

#[derive(Clone, Copy, Debug)]
pub struct ThreadCounts {
    pub runtime: usize,
    pub httpinject: usize,
    pub signing: usize,
}

struct Setup {
    assets: PathBuf,
    threads: ThreadCounts,
}

static SETUP: OnceLock<Setup> = OnceLock::new();

fn register_paths(lua: &Lua) -> anyhow::Result<()> {
    let setup = SETUP.get().context("benchmark setup is missing")?;
    lua.globals().set(
        "INJECTION_BENCH_ASSETS",
        setup.assets.to_string_lossy().as_ref(),
    )?;
    lua.globals().set(
        "INJECTION_BENCH_HTTPINJECT_THREADS",
        setup.threads.httpinject,
    )?;
    lua.globals()
        .set("INJECTION_BENCH_SIGNING_THREADS", setup.threads.signing)?;
    Ok(())
}

#[derive(Clone)]
pub struct Request(InjectV1Request);

impl Request {
    pub fn from_value(value: Value) -> anyhow::Result<Self> {
        let request: InjectV1Request = serde_json::from_value(value)?;
        ensure!(!request.recipients.is_empty(), "empty recipient list");
        ensure!(!request.deferred_generation, "generation must be immediate");
        Ok(Self(request))
    }
}

pub struct Session {
    runtime: tokio::runtime::Runtime,
    config: RefCell<config::LuaConfig>,
    auth: AuthInfo,
    threads: ThreadCounts,
}

impl Session {
    pub fn new(assets: &Path, threads: ThreadCounts) -> anyhow::Result<Self> {
        ensure!(threads.runtime > 0, "runtime thread count must be positive");
        SETUP
            .set(Setup {
                assets: assets.canonicalize()?,
                threads,
            })
            .map_err(|_| anyhow::anyhow!("create only one benchmark Session per process"))?;
        let mut builder = if threads.runtime == 1 {
            tokio::runtime::Builder::new_current_thread()
        } else {
            let mut builder = tokio::runtime::Builder::new_multi_thread();
            builder.worker_threads(threads.runtime);
            builder
        };
        let runtime = builder.enable_all().build()?;
        kumo_server_runtime::assign_main_runtime(runtime.handle().clone());
        config::register(kumo_server_common::register);
        config::register(crate::mod_kumo::register);
        config::register(message::dkim::register);
        config::register(register_paths);
        runtime.block_on(config::set_policy_path(assets.join("policy.lua")))?;
        let mut config = runtime.block_on(load_config())?;
        runtime.block_on(config.async_call_callback(&crate::PRE_INIT_SIG, ()))?;
        Ok(Self {
            runtime,
            config: RefCell::new(config),
            auth: AuthInfo::new_local_system(),
            threads,
        })
    }

    pub fn prepare<'a>(&'a self, input: &'a mut Request) -> anyhow::Result<Stages<'a>> {
        let original = input.clone();
        input.0.normalize()?;
        let request = &input.0;
        let compiled = self.runtime.block_on(request.compile())?;
        let sender = EnvelopeAddress::parse(&request.envelope_sender)?;
        let (context, _) = recipient_context(&request.recipients[0], &request.substitutions)?;
        let prepared = compiled.engine.prepare_context(&context)?;
        let rendered = match &compiled.body {
            CompiledBody::Builder {
                html_body: Some(template),
                ..
            } => template.render_prepared(&prepared)?,
            _ => anyhow::bail!("component benchmarks require an HTML builder request"),
        };
        let message = self.make_message(request, &compiled, &sender)?;
        self.http_hook(message.clone())?;
        self.runtime
            .block_on(message.remove_all_named_headers("DKIM-Signature"))?;
        let bytes = self.runtime.block_on(message.data())?;
        let parsed = ParsedEmail::parse(std::str::from_utf8(&bytes)?.to_owned())?;
        let key = DkimPrivateKey::rsa_key_file(
            SETUP
                .get()
                .unwrap()
                .assets
                .join("keys/bench_bench.example.key"),
        )?;
        match &key {
            DkimPrivateKey::OpenSSLRsa(rsa) => ensure!(rsa.size() == 256, "expected RSA-2048"),
            _ => anyhow::bail!("expected an RSA key"),
        }
        let signer = SignerBuilder::new()
            .with_signed_headers([
                "from",
                "to",
                "message-id",
                "date",
                "subject",
                "content-type",
                "mime-version",
                "list-unsubscribe",
                "list-unsubscribe-post",
            ])?
            .with_private_key(key)
            .with_selector("bench")
            .with_signing_domain("bench.example")
            .with_header_canonicalization(Type::Relaxed)
            .with_body_canonicalization(Type::Relaxed)
            .with_time(DateTime::with_ymd_and_hms(&chrono::Utc, 2021, 1, 1, 0, 0, 1).unwrap())
            .build()?;
        signer.sign(&parsed)?;
        Ok(Stages {
            session: self,
            original,
            request,
            compiled,
            sender,
            context,
            prepared,
            rendered,
            parsed,
            signer,
            recipient: Cell::new(0),
        })
    }

    fn make_message(
        &self,
        request: &InjectV1Request,
        compiled: &Compiled<'_>,
        sender: &EnvelopeAddress,
    ) -> anyhow::Result<Message> {
        self.runtime.block_on(super::make_message(
            sender,
            IpAddr::V4(Ipv4Addr::LOCALHOST),
            &request.recipients[0],
            request,
            compiled,
            &self.auth,
            &None,
            &None,
        ))
    }

    fn http_hook(&self, message: Message) -> anyhow::Result<usize> {
        self.runtime
            .block_on(self.config.borrow_mut().async_call_callback(
                &HTTP_MESSAGE_GENERATED,
                (message.clone(), SerdeWrappedValue(self.auth.clone())),
            ))?;
        self.message_bytes(message)
    }

    fn message_callback(
        &self,
        signature: &config::CallbackSignature<Message, ()>,
        message: Message,
    ) -> anyhow::Result<usize> {
        self.runtime.block_on(
            self.config
                .borrow_mut()
                .async_call_callback(signature, message.clone()),
        )?;
        self.message_bytes(message)
    }

    fn message_bytes(&self, message: Message) -> anyhow::Result<usize> {
        ensure!(
            self.runtime
                .block_on(message.get_meta_string("queue"))?
                .as_deref()
                == Some("null"),
            "benchmark policy must select the null queue"
        );
        Ok(self.runtime.block_on(message.data())?.len())
    }
}

pub struct BenchMessage(Message);

pub struct Stages<'a> {
    session: &'a Session,
    original: Request,
    request: &'a InjectV1Request,
    compiled: Compiled<'a>,
    sender: EnvelopeAddress,
    context: Value,
    prepared: PreparedContext,
    rendered: String,
    parsed: ParsedEmail<'static>,
    signer: Signer,
    recipient: Cell<usize>,
}

impl Stages<'_> {
    pub fn fresh_request(&self) -> Request {
        self.original.clone()
    }

    pub fn inject(&self, input: Request) -> anyhow::Result<usize> {
        let auth = self.session.auth.clone();
        let sender = self.sender.clone();
        let peer = IpAddr::V4(Ipv4Addr::LOCALHOST);
        let response = self
            .session
            .runtime
            .block_on(async {
                let result = if self.session.threads.httpinject > 0 {
                    HTTPINJECT
                        .spawn("injection benchmark", async move {
                            inject_v1_impl(auth, sender, peer, input.0, None, None).await
                        })?
                        .await?
                } else {
                    inject_v1_impl(auth, sender, peer, input.0, None, None).await
                };
                result.map_err(|err| anyhow::anyhow!("{err:?}"))
            })?
            .0;
        ensure!(response.fail_count == 0, "{:?}", response.errors);
        ensure!(
            response.success_count == self.request.recipients.len(),
            "recipient count mismatch"
        );
        Ok(response.success_count)
    }

    pub fn expand(&self) -> anyhow::Result<String> {
        let index = self.recipient.get();
        self.recipient
            .set((index + 1) % self.request.recipients.len());
        self.compiled
            .expand_for_recip(&self.request.recipients[index], &self.request.substitutions)
    }

    pub fn context_prepare(&self) -> anyhow::Result<PreparedContext> {
        self.compiled.engine.prepare_context(&self.context)
    }

    pub fn render_prepared(&self) -> anyhow::Result<String> {
        match &self.compiled.body {
            CompiledBody::Builder {
                html_body: Some(template),
                ..
            } => template.render_prepared(&self.prepared),
            _ => unreachable!(),
        }
    }

    pub fn mime_text_encode(&self) -> anyhow::Result<MimePart<'_>> {
        Ok(MimePart::new_text("text/html", self.rendered.as_str())?)
    }

    pub fn fresh_message(&self) -> anyhow::Result<BenchMessage> {
        Ok(BenchMessage(self.session.make_message(
            self.request,
            &self.compiled,
            &self.sender,
        )?))
    }

    pub fn preprocessed_message(&self) -> anyhow::Result<BenchMessage> {
        let message = self.fresh_message()?;
        self.session
            .message_callback(&BENCH_HEADERS, message.0.clone())?;
        Ok(message)
    }

    pub fn lua_hook(&self, message: BenchMessage) -> anyhow::Result<usize> {
        self.session.http_hook(message.0)
    }

    pub fn lua_headers(&self, message: BenchMessage) -> anyhow::Result<usize> {
        self.session.message_callback(&BENCH_HEADERS, message.0)
    }

    pub fn lua_signing(&self, message: BenchMessage) -> anyhow::Result<usize> {
        self.session.message_callback(&BENCH_SIGNING, message.0)
    }

    pub fn dkim_sign(&self) -> anyhow::Result<String> {
        Ok(self.signer.sign(&self.parsed)?)
    }

    pub fn dkim_body_hash(&self) -> anyhow::Result<String> {
        Ok(kumo_dkim::bench::body_hash(&self.parsed)?)
    }

    pub fn body_canonicalize(&self) -> Vec<u8> {
        kumo_dkim::bench::canonicalize_body(&self.parsed)
    }

    pub fn sha256(&self) -> Vec<u8> {
        kumo_dkim::bench::sha256_body(&self.parsed)
    }
}
