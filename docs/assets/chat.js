/* ePhone docs — ePn: the on-device docs assistant side panel.
 *
 * ePn runs fully in the browser with wllama (llama.cpp in WebAssembly, with
 * WebGPU when the browser offers it; CPU otherwise). Two fine-tuned models:
 *   ePn 1.5 — smarter, slower (default)
 *   ePn 0.5 — faster, lighter (fallback)
 * The GGUF files live on Hugging Face. A model downloads into the browser
 * cache on its first question; later visits load it from the cache.
 * No cloud AI and no account. Docs context comes from search-index.json.
 */
(() => {
  "use strict";

  const CHAT_CONFIG = {
    enabled: true,
    repo: "Disconnectedx/epn-gguf",
    wllamaModule: "https://cdn.jsdelivr.net/npm/@wllama/wllama@4.1.0/esm/index.js",
    wllamaWasm: "https://cdn.jsdelivr.net/npm/@wllama/wllama@4.1.0/esm/wasm/wllama.wasm",
    indexPath: "/ePhone/assets/search-index.json",
    storageKey: "ephone-epn-model",
    defaultModel: "epn-1.5",
    nCtx: 2048,
    repeatPenalty: 1.08,
    systemPrompt:
      "You are ePn, the ePhone docs assistant. Be friendly, natural and brief. " +
      "Answer from the docs; if something isn't covered, say so. " +
      "Never invent steps, sizes, versions or links.",
    models: {
      "epn-1.5": {
        label: "ePn 1.5",
        desc: "Smarter · slower · 1.0 GB",
        file: "ePn-1.5-Q4_K_M.gguf",
        size: "about 1.0 GB",
        // Size and download text are checked against the uploaded files.
        maxContext: 5,
        historyChars: 1100,
        maxTokens: 240,
        temperature: 0.3,
        topP: 0.9,
        topK: 40,
      },
      "epn-0.5": {
        label: "ePn 0.5",
        desc: "Faster · lighter · 0.4 GB",
        file: "ePn-0.5-Q4_K_M.gguf",
        size: "about 0.4 GB",
        maxContext: 3,
        historyChars: 800,
        maxTokens: 200,
        temperature: 0.35,
        topP: 0.9,
        topK: 40,
      },
    },
  };

  const STOP_WORDS = new Set(
    (
      "a about an and are as at be but by can could did do does for from get had has have how i if in into is it its " +
      "me my need no not of on or should so some that the their them then there these they this to too up use using " +
      "was we were what when where which who why will with would you your"
    ).split(" ")
  );

  const actions = document.querySelector(".top-actions");
  if (!actions) {
    return;
  }

  /* ------------------------------------------------------------- trigger */

  const trigger = document.createElement("button");
  trigger.type = "button";
  trigger.className = "chat-trigger";
  trigger.setAttribute("data-chat-open", "");
  trigger.setAttribute("aria-haspopup", "dialog");
  trigger.setAttribute("aria-controls", "ai-chat");
  trigger.setAttribute("aria-expanded", "false");
  trigger.setAttribute(
    "aria-label",
    CHAT_CONFIG.enabled ? "Open the ePn assistant" : "AI Chatbot assistant (coming soon)"
  );
  trigger.innerHTML =
    '<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3l1.9 5.1L19 10l-5.1 1.9L12 17l-1.9-5.1L5 10l5.1-1.9L12 3z"></path><path d="M19 15l.8 2.2L22 18l-2.2.8L19 21l-.8-2.2L16 18l2.2-.8L19 15z"></path></svg>' +
    '<span class="chat-trigger-label">' + (CHAT_CONFIG.enabled ? "ePn Chat" : "AI Chat") + "</span>" +
    (CHAT_CONFIG.enabled ? "" : '<span class="chat-trigger-soon">Soon</span>');
  const themeButton = actions.querySelector("[data-theme-toggle]");
  actions.insertBefore(trigger, themeButton || actions.firstChild);

  /* ------------------------------------------------------------- panel */

  const scrim = document.createElement("div");
  scrim.className = "chat-scrim";
  scrim.setAttribute("data-chat-close", "");
  scrim.setAttribute("aria-hidden", "true");

  const modelButtons = Object.entries(CHAT_CONFIG.models)
    .map(
      ([key, model]) =>
        `<button class="chat-model" type="button" role="radio" aria-checked="false" tabindex="-1" data-chat-model="${key}">` +
        `<span class="chat-model-name">${model.label}</span>` +
        `<span class="chat-model-desc">${model.desc}</span>` +
        `</button>`
    )
    .join("");

  const panel = document.createElement("aside");
  panel.className = "chat-panel" + (CHAT_CONFIG.enabled ? "" : " is-soon");
  panel.id = "ai-chat";
  panel.setAttribute("role", "dialog");
  panel.setAttribute("aria-modal", "true");
  panel.setAttribute("aria-labelledby", "chat-title");
  panel.setAttribute("aria-hidden", "true");
  panel.inert = true;
  panel.innerHTML = `
    <div class="chat-live" data-chat-live>
      <header class="chat-head">
        <span class="chat-avatar" aria-hidden="true"><svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor"><path d="M12 2.5l2 5.5 5.5 2-5.5 2-2 5.5-2-5.5L4.5 10 10 8l2-5.5z"/><path d="M19 15l.7 2.3L22 18l-2.3.7L19 21l-.7-2.3L16 18l2.3-.7L19 15z"/></svg></span>
        <div class="chat-head-text">
          <p class="chat-head-title" id="chat-title">ePn</p>
          <p class="chat-head-sub">ePhone docs assistant · on-device</p>
        </div>
        <span class="pill info">Local</span>
      </header>
      <div class="chat-models" role="radiogroup" aria-label="Model">${modelButtons}</div>
      <div class="chat-body" data-chat-messages aria-live="polite"></div>
      <div class="chat-chips">
        <button class="chat-chip" type="button" data-chat-suggest="How do I install ePhone?" disabled>How do I install ePhone?</button>
        <button class="chat-chip" type="button" data-chat-suggest="Which phones work best?" disabled>Which phones work best?</button>
        <button class="chat-chip" type="button" data-chat-suggest="Why is it slow?" disabled>Why is it slow?</button>
      </div>
      <div class="chat-foot">
        <form class="chat-composer" data-chat-form>
          <input class="chat-input" data-chat-input type="text" placeholder="Ask about ePhone…" aria-label="Ask ePn" autocomplete="off" spellcheck="false" disabled>
          <button class="chat-send" type="submit" aria-label="Send message" disabled>↑</button>
        </form>
        <p class="chat-note" data-chat-status>Runs on your device. No cloud, no account.</p>
        <div class="chat-foot-row">
          <p class="chat-note chat-note-dim">Answers can be wrong, so check the linked pages.</p>
          <button class="chat-clear" type="button" data-chat-clear>Delete model files</button>
        </div>
      </div>
    </div>
    <div class="chat-soon">
      <div class="chat-soon-card">
        <p class="chat-soon-kicker">Coming soon</p>
        <h2>AI Chatbot assistant</h2>
        <p>The AI Chatbot assistant feature is coming soon. It will answer questions about ePhone from these docs, on your device.</p>
        <p class="chat-soon-meta">On-device · No cloud AI · No account</p>
        <button class="btn primary small" type="button" data-chat-close>Got it</button>
      </div>
    </div>
    <button class="chat-panel-close" type="button" data-chat-close aria-label="Close chat">×</button>`;

  const live = panel.querySelector("[data-chat-live]");
  const picker = panel.querySelector(".chat-models");
  const messagesBox = panel.querySelector("[data-chat-messages]");
  const form = panel.querySelector("[data-chat-form]");
  const input = panel.querySelector("[data-chat-input]");
  const sendButton = form.querySelector(".chat-send");
  const statusLine = panel.querySelector("[data-chat-status]");
  const clearButton = panel.querySelector("[data-chat-clear]");
  const chips = Array.from(panel.querySelectorAll("[data-chat-suggest]"));

  if (!CHAT_CONFIG.enabled) {
    live.setAttribute("inert", "");
    live.setAttribute("aria-hidden", "true");
  }

  document.body.appendChild(scrim);
  document.body.appendChild(panel);

  /* ------------------------------------------------------------- state */

  const state = {
    open: false,
    enabled: CHAT_CONFIG.enabled,
    index: null,
    engine: null,
    engineKey: null,
    wllama: null,
    modelKey: CHAT_CONFIG.defaultModel,
    history: [],
    busy: false,
    phase: "idle",
    abort: null,
  };
  let lastFocus = null;

  function focusables() {
    return Array.from(panel.querySelectorAll("button, input, a[href]")).filter(
      (element) =>
        !element.disabled &&
        element.tabIndex >= 0 &&
        element.offsetParent !== null &&
        !element.closest("[inert]")
    );
  }

  function setOpen(open) {
    if (state.open === open) {
      return;
    }
    state.open = open;
    document.body.classList.toggle("chat-open", open);
    panel.setAttribute("aria-hidden", open ? "false" : "true");
    panel.inert = !open;
    trigger.setAttribute("aria-expanded", open ? "true" : "false");
    if (open) {
      lastFocus = document.activeElement;
      window.setTimeout(() => {
        const target = state.enabled ? input : panel.querySelector(".chat-soon .btn");
        if (target) {
          target.focus();
        }
      }, 60);
    } else {
      if (state.busy && state.phase === "generating") {
        stopGeneration();
      }
      if (lastFocus && typeof lastFocus.focus === "function") {
        lastFocus.focus();
        lastFocus = null;
      }
    }
  }

  trigger.addEventListener("click", () => setOpen(true));
  scrim.addEventListener("click", () => setOpen(false));
  panel.querySelectorAll("[data-chat-close]").forEach((node) => {
    node.addEventListener("click", () => setOpen(false));
  });

  document.addEventListener("keydown", (event) => {
    if (!state.open) {
      return;
    }
    const searchModal = document.getElementById("docs-search");
    if (searchModal && searchModal.classList.contains("open")) {
      return;
    }
    if (event.key === "Escape") {
      event.preventDefault();
      setOpen(false);
      return;
    }
    if (event.key === "Tab") {
      const items = focusables();
      if (items.length === 0) {
        return;
      }
      const first = items[0];
      const last = items[items.length - 1];
      if (event.shiftKey && document.activeElement === first) {
        event.preventDefault();
        last.focus();
      } else if (!event.shiftKey && document.activeElement === last) {
        event.preventDefault();
        first.focus();
      }
    }
  });

  /* ------------------------------------------------------------- docs lookup */

  async function loadDocsIndex() {
    if (state.index) {
      return state.index;
    }
    const response = await fetch(CHAT_CONFIG.indexPath);
    if (!response.ok) {
      throw new Error("docs index not found");
    }
    const data = await response.json();
    state.index = Array.isArray(data) ? data : [];
    return state.index;
  }

  function scoreEntry(entry, terms) {
    const title = (entry.title || "").toLowerCase();
    const section = (entry.section || "").toLowerCase();
    const text = (entry.text || "").toLowerCase();
    let score = 0;
    for (const term of terms) {
      if (title.includes(term)) score += 6;
      if (section.includes(term)) score += 3;
      if (text.includes(term)) score += 1;
    }
    return score;
  }

  function retrieveDocs(question, model) {
    if (!state.index) {
      return [];
    }
    const words = question.toLowerCase().replace(/[^a-z0-9\s.+-]/g, " ").split(/\s+/);
    const terms = [];
    words.forEach((word) => {
      if (word.length < 2 || STOP_WORDS.has(word)) {
        return;
      }
      terms.push(word);
      if (word.length > 4 && word.endsWith("s")) {
        terms.push(word.slice(0, -1));
      }
    });
    if (terms.length === 0) {
      return [];
    }
    return state.index
      .map((entry) => ({ entry, score: scoreEntry(entry, terms) }))
      .filter((item) => item.score > 0)
      .sort((a, b) => b.score - a.score)
      .slice(0, model.maxContext)
      .map((item) => item.entry);
  }

  function buildMessages(question, sources, model) {
    const context = sources.length
      ? sources
          .map(
            (entry, position) =>
              `[${position + 1}] ${entry.section || "ePhone Docs"} — ${entry.title}: ${entry.text} (${entry.url})`
          )
          .join("\n")
      : "(no matching docs section)";
    const history = [];
    let budget = model.historyChars;
    for (let index = state.history.length - 1; index >= 0; index -= 1) {
      const message = state.history[index];
      if (message.content.length > budget) {
        break;
      }
      history.unshift(message);
      budget -= message.content.length;
    }
    return [
      { role: "system", content: CHAT_CONFIG.systemPrompt + "\n\nDocs context:\n" + context },
      ...history,
      { role: "user", content: question },
    ];
  }

  /* ------------------------------------------------------------- local model */

  function setStatus(text) {
    statusLine.textContent = text;
  }

  function idleStatus() {
    const model = CHAT_CONFIG.models[state.modelKey];
    if (state.engine && state.engineKey === state.modelKey) {
      return `${model.label} is ready. Runs on this device.`;
    }
    if (state.modelKey === "epn-1.5" && !("gpu" in navigator)) {
      return "No WebGPU here, so ePn 0.5 is faster. ePn 1.5 loads on your first question.";
    }
    return `${model.label} loads on your first question (${model.size}).`;
  }

  function modelUrl(model) {
    return `https://huggingface.co/${CHAT_CONFIG.repo}/resolve/main/${model.file}`;
  }

  async function loadWllama() {
    if (!state.wllama) {
      state.wllama = await import(CHAT_CONFIG.wllamaModule);
    }
    return state.wllama;
  }

  async function disposeEngine() {
    const engine = state.engine;
    state.engine = null;
    state.engineKey = null;
    if (engine) {
      try {
        await engine.exit();
      } catch (error) {
        /* already gone */
      }
    }
  }

  async function ensureEngine(modelKey, bubble) {
    if (state.engine && state.engineKey === modelKey) {
      return state.engine;
    }
    await disposeEngine();
    const model = CHAT_CONFIG.models[modelKey];
    const { Wllama } = await loadWllama();
    setStatus(`Loading ${model.label}…`);
    if (bubble) {
      bubble.textContent = `Loading ${model.label}…`;
    }
    const instance = new Wllama({ default: CHAT_CONFIG.wllamaWasm });
    let lastPercent = -1;
    try {
      await instance.loadModelFromUrl(modelUrl(model), {
        n_ctx: CHAT_CONFIG.nCtx,
        progressCallback: ({ loaded, total }) => {
          if (!total) {
            if (bubble) {
              bubble.textContent = `Downloading ${model.label}… ${(loaded / 1e6).toFixed(0)} MB`;
            }
            return;
          }
          const percent = Math.min(100, Math.round((loaded / total) * 100));
          if (percent === lastPercent) {
            return;
          }
          lastPercent = percent;
          const text =
            percent >= 100
              ? `Starting ${model.label}…`
              : `Downloading ${model.label}… ${percent}% · first time only`;
          setStatus(text);
          if (bubble) {
            bubble.textContent = text;
          }
        },
      });
    } catch (error) {
      try {
        await instance.exit();
      } catch (exitError) {
        /* not loaded */
      }
      throw error;
    }
    state.engine = instance;
    state.engineKey = modelKey;
    return instance;
  }

  /* ------------------------------------------------------------- messages */

  function addMessage(role, text) {
    const bubble = document.createElement("div");
    bubble.className = "chat-msg " + role;
    bubble.textContent = text;
    messagesBox.appendChild(bubble);
    messagesBox.scrollTop = messagesBox.scrollHeight;
    return bubble;
  }

  function addSources(bubble, sources) {
    const seen = new Set();
    sources.forEach((entry) => {
      if (!entry.url || seen.has(entry.url)) {
        return;
      }
      seen.add(entry.url);
      const link = document.createElement("a");
      link.className = "chat-source";
      link.href = entry.url;
      link.textContent = (entry.section || entry.title || "Docs") + " →";
      bubble.appendChild(link);
    });
  }

  function resetConversation() {
    state.history = [];
    messagesBox.innerHTML = "";
    const model = CHAT_CONFIG.models[state.modelKey];
    addMessage(
      "bot",
      `Hi, I'm ePn. Ask me anything about ePhone: installing it, picking a phone, or fixing a problem. ` +
        `I'm ${model.label} and I run on your device.`
    );
  }

  function updateComposer() {
    const generating = state.busy && state.phase === "generating";
    input.disabled = state.busy || !state.enabled;
    sendButton.classList.toggle("is-stop", generating);
    sendButton.textContent = generating ? "■" : "↑";
    sendButton.setAttribute("aria-label", generating ? "Stop the answer" : "Send message");
    sendButton.disabled = state.busy ? !generating : false;
    chips.forEach((chip) => {
      chip.disabled = state.busy;
    });
    picker.querySelectorAll("[data-chat-model]").forEach((button) => {
      button.disabled = state.busy;
    });
  }

  function stopGeneration() {
    if (state.abort) {
      try {
        state.abort.abort();
      } catch (error) {
        /* already stopped */
      }
    }
  }

  async function send(question) {
    if (!state.enabled || state.busy || !question) {
      return;
    }
    const modelKey = state.modelKey;
    const model = CHAT_CONFIG.models[modelKey];
    state.busy = true;
    state.phase = "loading";
    state.abort = null;
    updateComposer();
    addMessage("user", question);
    const bubble = addMessage("bot", "");
    bubble.classList.add("pending");
    let sources = [];
    let answer = "";
    let abort = null;
    try {
      try {
        await loadDocsIndex();
        sources = retrieveDocs(question, model);
      } catch (error) {
        sources = [];
      }
      if (!state.engine || state.engineKey !== modelKey) {
        bubble.textContent = `Loading ${model.label}…`;
        await ensureEngine(modelKey, bubble);
        // The user cannot switch models while busy, so this is still the same model.
      }
      setStatus(`${model.label} is thinking…`);
      bubble.textContent = "…";
      abort = new AbortController();
      state.abort = abort;
      state.phase = "generating";
      updateComposer();
      await state.engine.createChatCompletion({
        messages: buildMessages(question, sources, model),
        stream: true,
        max_tokens: model.maxTokens,
        temperature: model.temperature,
        top_p: model.topP,
        top_k: model.topK,
        penalty_repeat: CHAT_CONFIG.repeatPenalty,
        abortSignal: abort.signal,
        onData: (chunk) => {
          const choice = chunk && chunk.choices && chunk.choices[0];
          const piece = choice && choice.delta && choice.delta.content;
          if (piece) {
            answer += piece;
            bubble.textContent = answer;
            messagesBox.scrollTop = messagesBox.scrollHeight;
          }
        },
      });
      answer = answer.trim();
      bubble.classList.remove("pending");
      if (abort.signal.aborted) {
        bubble.textContent = answer || "Stopped.";
        if (answer) {
          addSources(bubble, sources);
        }
      } else if (!answer) {
        bubble.textContent = "I could not find an answer in the docs. Try the search box or ask on Discord.";
      } else {
        bubble.textContent = answer;
        addSources(bubble, sources);
        state.history.push({ role: "user", content: question });
        state.history.push({ role: "assistant", content: answer });
      }
      messagesBox.scrollTop = messagesBox.scrollHeight;
      setStatus(idleStatus());
    } catch (error) {
      bubble.classList.remove("pending");
      if (abort && abort.signal.aborted) {
        answer = answer.trim();
        bubble.textContent = answer || "Stopped.";
        if (answer) {
          addSources(bubble, sources);
        }
        setStatus(idleStatus());
      } else {
        const detail = error && error.message ? String(error.message).trim() : "";
        const shortDetail = detail.length > 150 ? detail.slice(0, 147) + "…" : detail;
        const detailText = shortDetail ? " " + shortDetail.replace(/[.\s]+$/, "") + "." : "";
        bubble.textContent =
          `Sorry, ${model.label} could not answer.` +
          detailText +
          (modelKey !== "epn-0.5" ? " You can try ePn 0.5 instead." : "");
        setStatus(state.engine && state.engineKey === modelKey ? "Model error. Try again." : "Model did not load.");
      }
    } finally {
      state.busy = false;
      state.phase = "idle";
      state.abort = null;
      updateComposer();
      messagesBox.scrollTop = messagesBox.scrollHeight;
    }
  }

  /* ------------------------------------------------------------- model picker */

  function updatePicker() {
    picker.querySelectorAll("[data-chat-model]").forEach((button) => {
      const active = button.getAttribute("data-chat-model") === state.modelKey;
      button.setAttribute("aria-checked", active ? "true" : "false");
      button.tabIndex = active ? 0 : -1;
    });
  }

  async function selectModel(key) {
    if (!state.enabled || state.busy || !CHAT_CONFIG.models[key] || key === state.modelKey) {
      return;
    }
    state.modelKey = key;
    try {
      localStorage.setItem(CHAT_CONFIG.storageKey, key);
    } catch (error) {
      /* private mode */
    }
    updatePicker();
    await disposeEngine();
    resetConversation();
    setStatus(idleStatus());
    if (state.open) {
      input.focus();
    }
  }

  picker.addEventListener("click", (event) => {
    const button = event.target.closest("[data-chat-model]");
    if (!button || button.disabled) {
      return;
    }
    selectModel(button.getAttribute("data-chat-model"));
  });

  picker.addEventListener("keydown", (event) => {
    const keys = Object.keys(CHAT_CONFIG.models);
    const current = keys.indexOf(state.modelKey);
    let next = -1;
    if (event.key === "ArrowRight" || event.key === "ArrowDown") {
      next = (current + 1) % keys.length;
    } else if (event.key === "ArrowLeft" || event.key === "ArrowUp") {
      next = (current - 1 + keys.length) % keys.length;
    }
    if (next < 0) {
      return;
    }
    event.preventDefault();
    if (state.busy) {
      return;
    }
    selectModel(keys[next]).then(() => {
      const active = picker.querySelector('[aria-checked="true"]');
      if (active) {
        active.focus();
      }
    });
  });

  /* ------------------------------------------------------------- cache */

  async function clearModels() {
    if (state.busy) {
      return;
    }
    clearButton.disabled = true;
    setStatus("Deleting model files…");
    try {
      await disposeEngine();
      const { Wllama } = await loadWllama();
      const temp = new Wllama({ default: CHAT_CONFIG.wllamaWasm });
      await temp.cacheManager.clear();
      await temp.exit();
      resetConversation();
      setStatus("Model files deleted. They download again on your next question.");
    } catch (error) {
      setStatus("Could not delete the model files.");
    } finally {
      clearButton.disabled = false;
    }
  }

  clearButton.addEventListener("click", clearModels);

  /* ------------------------------------------------------------- events and start */

  form.addEventListener("submit", (event) => {
    event.preventDefault();
    if (!state.enabled) {
      return;
    }
    if (state.busy) {
      if (state.phase === "generating") {
        stopGeneration();
      }
      return;
    }
    const question = input.value.trim();
    if (!question) {
      return;
    }
    input.value = "";
    send(question);
  });

  chips.forEach((chip) => {
    chip.addEventListener("click", () => {
      if (!state.enabled || state.busy) {
        return;
      }
      send(chip.getAttribute("data-chat-suggest") || "");
    });
  });

  function activate() {
    panel.classList.remove("is-soon");
    live.inert = false;
    live.removeAttribute("inert");
    live.removeAttribute("aria-hidden");
    trigger.setAttribute("aria-label", "Open the ePn assistant");
    try {
      const saved = localStorage.getItem(CHAT_CONFIG.storageKey);
      if (saved && CHAT_CONFIG.models[saved]) {
        state.modelKey = saved;
      }
    } catch (error) {
      /* private mode */
    }
    updatePicker();
    resetConversation();
    updateComposer();
    setStatus(idleStatus());
  }

  if (state.enabled) {
    activate();
  }
})();
