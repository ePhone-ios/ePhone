/* ePhone docs — AI Chatbot assistant side panel.
 *
 * Step 1 setup: the side panel, the docs lookup and the local model wiring are
 * in place. Everything is gated by CHAT_CONFIG.enabled. While it is false the
 * panel opens as a blurred preview with a "coming soon" note and loads nothing
 * (no model, no network). Flip enabled to true when the model is tested.
 *
 * The model runs in the browser (WebGPU) through WebLLM. No cloud AI and no
 * account. The docs context comes from /ePhone/assets/search-index.json.
 */
(() => {
  "use strict";

  const CHAT_CONFIG = {
    enabled: false,
    // Small ready model for the browser (WebLLM prebuilt). Step 2: host our
    // fine-tuned model and point this at its model id.
    model: "Qwen2.5-0.5B-Instruct-q4f16_1-MLC",
    modelLabel: "Qwen2.5 0.5B",
    library: "https://esm.run/@mlc-ai/web-llm",
    indexPath: "/ePhone/assets/search-index.json",
    maxContext: 5,
    maxHistory: 12,
    systemPrompt: [
      "You are the AI Chatbot assistant for the ePhone docs.",
      "ePhone is a free iPhone app that runs virtual phones with QEMU and the S5LBox iPhone 3G engine.",
      "Answer only from the ePhone docs context below. If the answer is not in the context, say so and point to /ePhone/faq/ or the Discord server.",
      "Keep answers short and plain. Use simple words. Do not invent steps, sizes, links or version numbers.",
      "Name the docs page you used.",
    ].join(" "),
  };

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
    CHAT_CONFIG.enabled ? "Open the AI Chatbot assistant" : "AI Chatbot assistant (coming soon)"
  );
  trigger.innerHTML =
    '<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3l1.9 5.1L19 10l-5.1 1.9L12 17l-1.9-5.1L5 10l5.1-1.9L12 3z"></path><path d="M19 15l.8 2.2L22 18l-2.2.8L19 21l-.8-2.2L16 18l2.2-.8L19 15z"></path></svg>' +
    '<span class="chat-trigger-label">AI Chat</span>' +
    (CHAT_CONFIG.enabled ? "" : '<span class="chat-trigger-soon">Soon</span>');
  const themeButton = actions.querySelector("[data-theme-toggle]");
  actions.insertBefore(trigger, themeButton || actions.firstChild);

  /* ------------------------------------------------------------- panel */

  const scrim = document.createElement("div");
  scrim.className = "chat-scrim";
  scrim.setAttribute("data-chat-close", "");
  scrim.setAttribute("aria-hidden", "true");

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
        <div>
          <p class="chat-head-title">AI Chatbot assistant</p>
          <p class="chat-head-sub">On-device · ${CHAT_CONFIG.modelLabel}</p>
        </div>
        <span class="pill info">Local</span>
      </header>
      <div class="chat-body" data-chat-messages aria-live="polite">
        <div class="chat-msg bot">Hi! I can answer questions about ePhone from these docs. Everything runs on your device.</div>
        <div class="chat-msg user">How do I install ePhone?</div>
        <div class="chat-msg bot">Download the IPA, sign it with your Apple ID and open the app. On supported iOS versions, TrollStore works too.<a class="chat-source" href="/ePhone/installation/">Install ePhone →</a></div>
      </div>
      <div class="chat-chips">
        <button class="chat-chip" type="button" data-chat-suggest="How do I install ePhone?" disabled>How do I install ePhone?</button>
        <button class="chat-chip" type="button" data-chat-suggest="Why is it slow?" disabled>Why is it slow?</button>
        <button class="chat-chip" type="button" data-chat-suggest="What is QuantumOS?" disabled>What is QuantumOS?</button>
      </div>
      <div class="chat-foot">
        <form class="chat-composer" data-chat-form>
          <input class="chat-input" data-chat-input type="text" placeholder="Ask about ePhone…" aria-label="Ask the AI Chatbot assistant" autocomplete="off" spellcheck="false" disabled>
          <button class="chat-send" type="submit" aria-label="Send message" disabled>↑</button>
        </form>
        <p class="chat-note" data-chat-status>Runs in your browser. No cloud, no account.</p>
      </div>
    </div>
    <div class="chat-soon">
      <div class="chat-soon-card">
        <p class="chat-soon-kicker">Coming soon</p>
        <h2 id="chat-title">AI Chatbot assistant</h2>
        <p>The AI Chatbot assistant feature is coming soon. It will answer questions about ePhone from these docs, on your device.</p>
        <p class="chat-soon-meta">On-device · No cloud AI · No account</p>
        <button class="btn primary small" type="button" data-chat-close>Got it</button>
      </div>
    </div>
    <button class="chat-panel-close" type="button" data-chat-close aria-label="Close chat">×</button>`;

  const live = panel.querySelector("[data-chat-live]");
  const messagesBox = panel.querySelector("[data-chat-messages]");
  const form = panel.querySelector("[data-chat-form]");
  const input = panel.querySelector("[data-chat-input]");
  const sendButton = form.querySelector(".chat-send");
  const statusLine = panel.querySelector("[data-chat-status]");
  const chips = Array.from(panel.querySelectorAll("[data-chat-suggest]"));

  if (!CHAT_CONFIG.enabled) {
    live.setAttribute("inert", "");
    live.setAttribute("aria-hidden", "true");
  }

  document.body.appendChild(scrim);
  document.body.appendChild(panel);

  /* ------------------------------------------------------------- open and close */

  const state = {
    open: false,
    enabled: CHAT_CONFIG.enabled,
    index: null,
    engine: null,
    history: [],
    busy: false,
  };
  let lastFocus = null;

  function focusables() {
    return Array.from(panel.querySelectorAll("button, input, a[href]")).filter(
      (element) => !element.disabled && element.offsetParent !== null && !element.closest("[inert]")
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
    } else if (lastFocus && typeof lastFocus.focus === "function") {
      lastFocus.focus();
      lastFocus = null;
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

  function retrieveDocs(question) {
    if (!state.index) {
      return [];
    }
    const terms = question
      .toLowerCase()
      .split(/\s+/)
      .filter((term) => term.length > 1);
    if (terms.length === 0) {
      return [];
    }
    return state.index
      .map((entry) => ({ entry, score: scoreEntry(entry, terms) }))
      .filter((item) => item.score > 0)
      .sort((a, b) => b.score - a.score)
      .slice(0, CHAT_CONFIG.maxContext)
      .map((item) => item.entry);
  }

  function buildMessages(question, sources) {
    const context = sources.length
      ? sources
          .map(
            (entry, position) =>
              `[${position + 1}] ${entry.section || "ePhone Docs"} — ${entry.title}: ${entry.text} (${entry.url})`
          )
          .join("\n")
      : "(no matching docs section)";
    return [
      { role: "system", content: CHAT_CONFIG.systemPrompt + "\n\nDocs context:\n" + context },
      ...state.history,
      { role: "user", content: question },
    ];
  }

  /* ------------------------------------------------------------- local model */

  function setStatus(text) {
    statusLine.textContent = text;
  }

  async function ensureEngine() {
    if (state.engine) {
      return state.engine;
    }
    if (!("gpu" in navigator)) {
      throw new Error("This browser cannot run the local model (WebGPU is missing). Try a newer browser.");
    }
    setStatus("Loading the local model… 0%");
    const webllm = await import(CHAT_CONFIG.library);
    state.engine = await webllm.CreateMLCEngine(CHAT_CONFIG.model, {
      initProgressCallback: (progress) => {
        const percent = Math.round((progress.progress || 0) * 100);
        setStatus("Loading the local model… " + percent + "%");
      },
    });
    setStatus("Runs in your browser. No cloud, no account.");
    return state.engine;
  }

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

  async function send(question) {
    if (!state.enabled || state.busy || !question) {
      return;
    }
    state.busy = true;
    sendButton.disabled = true;
    addMessage("user", question);
    const bubble = addMessage("bot", "…");
    bubble.classList.add("pending");
    try {
      await loadDocsIndex();
      const sources = retrieveDocs(question);
      const engine = await ensureEngine();
      setStatus("Thinking on your device…");
      const stream = await engine.chat.completions.create({
        messages: buildMessages(question, sources),
        stream: true,
      });
      let answer = "";
      for await (const chunk of stream) {
        const choice = chunk.choices && chunk.choices[0];
        answer += (choice && choice.delta && choice.delta.content) || "";
        if (answer) {
          bubble.textContent = answer;
        }
        messagesBox.scrollTop = messagesBox.scrollHeight;
      }
      answer = answer.trim();
      if (!answer) {
        answer = "I could not find an answer in the docs. Try the search box or ask on Discord.";
      }
      bubble.classList.remove("pending");
      bubble.textContent = answer;
      addSources(bubble, sources);
      state.history.push({ role: "user", content: question });
      state.history.push({ role: "assistant", content: answer });
      if (state.history.length > CHAT_CONFIG.maxHistory) {
        state.history = state.history.slice(-CHAT_CONFIG.maxHistory);
      }
      messagesBox.scrollTop = messagesBox.scrollHeight;
      setStatus("Runs in your browser. No cloud, no account.");
    } catch (error) {
      bubble.classList.remove("pending");
      bubble.textContent = (error && error.message) || "The local model could not answer. Try again.";
      setStatus("Local model error.");
    } finally {
      state.busy = false;
      sendButton.disabled = false;
    }
  }

  function activate() {
    panel.classList.remove("is-soon");
    live.inert = false;
    live.removeAttribute("inert");
    live.removeAttribute("aria-hidden");
    trigger.setAttribute("aria-label", "Open the AI Chatbot assistant");
    messagesBox.innerHTML = "";
    input.disabled = false;
    sendButton.disabled = false;
    chips.forEach((chip) => {
      chip.disabled = false;
    });
    addMessage("bot", "Hi! I can answer questions about ePhone from these docs. Everything runs on your device.");
    setStatus("Runs in your browser. No cloud, no account.");
  }

  form.addEventListener("submit", (event) => {
    event.preventDefault();
    if (!state.enabled) {
      return;
    }
    const question = input.value.trim();
    if (!question || state.busy) {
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

  if (state.enabled) {
    activate();
  }
})();
