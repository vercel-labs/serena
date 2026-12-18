#if os(macOS) || os(Linux)
  internal enum MockDylibSourceBuilder {
    static func build(logPath: String, config: MockDylibConfig) -> String {
      headerAndActionTypes()
        + stateAndLogging(logPath: logPath)
        + nodeBuilderFunctions(config: config)
        + textBuilderFunctions(config: config)
        + treeBuilderFunctions(config: config)
        + actionEmissionHelpers()
        + adapterCommonHelpers(config: config)
        + macOSPlatformFunctions(config: config)
        + linuxPlatformFunctions(config: config)
    }

    private static func headerAndActionTypes() -> String {
      """
      #include <stdatomic.h>
      #include <stdbool.h>
      #include <stddef.h>
      #include <stdint.h>
      #include <stdio.h>
      #include <stdlib.h>
      #include <string.h>
      #include <unistd.h>

      typedef struct { double x0, y0, x1, y1; } mock_rect;
      typedef struct { uint8_t bytes[16]; } mock_tree_id;
      typedef struct { double x, y; } mock_point;
      typedef struct { uint64_t node; size_t character_index; } mock_text_position;
      typedef struct { mock_text_position anchor; mock_text_position focus; } mock_text_selection;

      typedef enum {
        MOCK_ACTION_DATA_CUSTOM_ACTION = 0,
        MOCK_ACTION_DATA_VALUE = 1,
        MOCK_ACTION_DATA_NUMERIC_VALUE = 2,
        MOCK_ACTION_DATA_SCROLL_UNIT = 3,
        MOCK_ACTION_DATA_SCROLL_HINT = 4,
        MOCK_ACTION_DATA_SCROLL_TO_POINT = 5,
        MOCK_ACTION_DATA_SET_SCROLL_OFFSET = 6,
        MOCK_ACTION_DATA_SET_TEXT_SELECTION = 7,
      } mock_action_data_tag;

      typedef struct {
        mock_action_data_tag tag;
        union {
          struct { int32_t custom_action; };
          struct { char *value; };
          struct { double numeric_value; };
          struct { uint8_t scroll_unit; };
          struct { uint8_t scroll_hint; };
          struct { mock_point scroll_to_point; };
          struct { mock_point set_scroll_offset; };
          struct { mock_text_selection set_text_selection; };
        };
      } mock_action_data;

      typedef struct {
        bool has_value;
        mock_action_data value;
      } mock_opt_action_data;

      typedef struct {
        uint8_t action;
        mock_tree_id target_tree;
        uint64_t target_node;
        mock_opt_action_data data;
      } mock_action_request;

      """
    }

    private static func stateAndLogging(logPath: String) -> String {
      """
      typedef void *(*tree_factory_fn)(void *);
      typedef void (*action_fn)(mock_action_request *, void *);
      typedef void (*deact_fn)(void *);

      typedef struct {
        uint8_t role;
        mock_rect bounds;
        char label[64];
        char value[64];
        int disabled;
        int selected_state;
        uint32_t actions;
        int child_count;
      } mock_node;

      typedef struct {
        size_t cap;
        uint64_t focus;
        uint64_t root_id;
        int has_tree;
      } mock_update;

      typedef struct {
        action_fn on_action;
        void *action_ctx;
        int fired_actions;
        tree_factory_fn activate;
        void *activation_ctx;
        int attempts;
      } mock_adapter;

      static const char *g_log_path = "\(logPath)";
      static atomic_int g_in_native_op = 0;
      static atomic_int g_live_adapters = 0;
      static atomic_int g_actions_allocated = 0;
      static atomic_int g_actions_freed = 0;
      static void *retired_ctx;

      static void append_log(const char *line) {
        FILE *f = fopen(g_log_path, "a");
        if (!f) return;
        fputs(line, f);
        fputc('\\n', f);
        fflush(f);
        fclose(f);
      }

      static mock_action_request *alloc_action_request(uint8_t action, uint64_t target_node) {
        mock_action_request *req = (mock_action_request *)calloc(1, sizeof(mock_action_request));
        if (!req) return NULL;
        req->action = action;
        req->target_tree.bytes[0] = 0xAA;
        req->target_tree.bytes[15] = 0x55;
        req->target_node = target_node;
        atomic_fetch_add(&g_actions_allocated, 1);
        return req;
      }

      """
    }

    private static func nodeBuilderFunctions(config: MockDylibConfig) -> String {
      let treeNew = config.multiTreeABI ? "accesskit_tree_info_new" : "accesskit_tree_new"
      let treeID =
        config.multiTreeABI
        ? "mock_tree_id accesskit_tree_update_get_tree_id(void *u) { return (mock_tree_id){0}; }"
        : ""
      let setSelected =
        config.includeNodeSetSelected
        ? "void accesskit_node_set_selected(void *p, bool v) { "
          + "mock_node *n = (mock_node *)p; if (n) n->selected_state = v ? 2 : 1; }"
        : ""
      return """
        \(treeID)
        void accesskit_node_free(void *p) { free(p); }
        void *accesskit_node_new(uint8_t role) {
          mock_node *n = (mock_node *)calloc(1, sizeof(mock_node));
          if (n) n->role = role;
          return n;
        }
        void accesskit_node_set_live(void *p, uint8_t v) { (void)p; (void)v; }
        void accesskit_node_set_label(void *p, const char *s) {
          mock_node *n = (mock_node *)p;
          if (n && s) snprintf(n->label, sizeof(n->label), "%s", s);
        }
        void accesskit_node_push_child(void *p, uint64_t c) {
          (void)c;
          mock_node *n = (mock_node *)p;
          if (n) n->child_count++;
        }
        void accesskit_node_set_bounds(void *p, mock_rect r) {
          mock_node *n = (mock_node *)p;
          if (n) n->bounds = r;
        }
        void accesskit_node_add_action(void *p, uint8_t a) {
          mock_node *n = (mock_node *)p;
          if (n && a < 32) n->actions |= (1u << a);
        }
        void accesskit_node_set_value(void *p, const char *s) {
          mock_node *n = (mock_node *)p;
          if (n && s) snprintf(n->value, sizeof(n->value), "%s", s);
        }
        void accesskit_node_set_disabled(void *p) {
          mock_node *n = (mock_node *)p;
          if (n) n->disabled = 1;
        }
        \(setSelected)
        void *\(treeNew)(uint64_t root_id) {
          uint64_t *r = (uint64_t *)malloc(sizeof(uint64_t));
          if (r) *r = root_id;
          return r;
        }

        """
    }

    private static func textBuilderFunctions(config: MockDylibConfig) -> String {
      let wordStarts =
        config.includeWordStarts
        ? "void accesskit_node_set_word_starts(void *p, size_t n, const uint8_t *v) {}" : ""
      return """
        \(wordStarts)
        void accesskit_node_set_character_lengths(void *p, size_t n, const uint8_t *v) {}
        void accesskit_node_set_character_positions(void *p, size_t n, const float *v) {}
        void accesskit_node_set_character_widths(void *p, size_t n, const float *v) {}
        void accesskit_node_set_text_direction(void *p, uint8_t v) {}
        void accesskit_node_set_previous_on_line(void *p, uint64_t id) {}
        void accesskit_node_set_next_on_line(void *p, uint64_t id) {}
        void accesskit_node_set_text_selection(void *p, mock_text_selection s) {
          char buf[160];
          snprintf(buf, sizeof(buf), "TEXT %llu@%zu %llu@%zu",
                   (unsigned long long)s.anchor.node, s.anchor.character_index,
                   (unsigned long long)s.focus.node, s.focus.character_index);
          append_log(buf);
        }

        """
    }

    private static func treeBuilderFunctions(config: MockDylibConfig) -> String {
      let setTree =
        config.multiTreeABI
        ? "accesskit_tree_update_set_tree_info" : "accesskit_tree_update_set_tree"
      let actionFreeSource =
        config.includeActionRequestFree
        ? """
        void accesskit_action_request_free(mock_action_request *req) {
          if (!req) return;
          char buf[96];
          snprintf(
            buf, sizeof(buf), "ACTION_FREE target=%llu", (unsigned long long)req->target_node
          );
          append_log(buf);
          if (req->data.has_value && req->data.value.tag == MOCK_ACTION_DATA_VALUE) {
            free(req->data.value.value);
          }
          free(req);
          atomic_fetch_add(&g_actions_freed, 1);
        }
        """
        : ""
      return """
        void *accesskit_tree_update_with_capacity_and_focus(size_t cap, uint64_t focus) {
          mock_update *u = (mock_update *)calloc(1, sizeof(mock_update));
          if (u) { u->cap = cap; u->focus = focus; }
          char buf[128];
          snprintf(buf, sizeof(buf), "UPDATE cap=%zu focus=%llu", cap, (unsigned long long)focus);
          append_log(buf);
          return u;
        }
        void accesskit_tree_update_push_node(void *up, uint64_t id, void *np) {
          (void)up;
          mock_node *n = (mock_node *)np;
          if (!n) return;
          char buf[256];
          const char *sel =
            n->selected_state == 2 ? "true" : (n->selected_state == 1 ? "false" : "none");
          snprintf(
            buf, sizeof(buf),
            "NODE id=%llu role=%u x0=%.1f y0=%.1f x1=%.1f y1=%.1f "
            "label=%s value=%s disabled=%d selected=%s",
            (unsigned long long)id, (unsigned)n->role,
            n->bounds.x0, n->bounds.y0, n->bounds.x1, n->bounds.y1,
            n->label, n->value, n->disabled, sel
          );
          append_log(buf);
          free(n);
        }
        void \(setTree)(void *up, void *tp) {
          mock_update *u = (mock_update *)up;
          uint64_t *r = (uint64_t *)tp;
          if (u && r) {
            u->root_id = *r;
            u->has_tree = 1;
            char buf[96];
            snprintf(buf, sizeof(buf), "TREE root=%llu", (unsigned long long)*r);
            append_log(buf);
          }
          free(r);
        }
        void accesskit_tree_update_free(void *up) { free(up); }
        \(actionFreeSource)

        """
    }
  }

  extension MockDylibSourceBuilder {
    private static func actionEmissionHelpers() -> String {
      """
      static void emit_sample_actions(mock_adapter *a) {
        mock_action_request *r1 = alloc_action_request(0, 2ULL);
        if (r1) a->on_action(r1, a->action_ctx);

        mock_action_request *r2 = alloc_action_request(20, 3ULL);
        if (r2) {
          r2->data.has_value = true;
          r2->data.value.tag = MOCK_ACTION_DATA_VALUE;
          r2->data.value.value = strdup("hello-native");
          a->on_action(r2, a->action_ctx);
        }

        mock_action_request *r3 = alloc_action_request(20, 4ULL);
        if (r3) {
          r3->data.has_value = true;
          r3->data.value.tag = MOCK_ACTION_DATA_NUMERIC_VALUE;
          r3->data.value.numeric_value = 42.5;
          a->on_action(r3, a->action_ctx);
        }

        mock_action_request *r4 = alloc_action_request(20, 5ULL);
        if (r4) {
          r4->data.has_value = true;
          r4->data.value.tag = MOCK_ACTION_DATA_NUMERIC_VALUE;
          r4->data.value.numeric_value = 0.0;
          a->on_action(r4, a->action_ctx);
        }

        mock_action_request *r5 = alloc_action_request(5, 6ULL);
        if (r5) {
          r5->data.has_value = true;
          r5->data.value.tag = MOCK_ACTION_DATA_CUSTOM_ACTION;
          r5->data.value.custom_action = 7;
          a->on_action(r5, a->action_ctx);
        }

        mock_action_request *r6 = alloc_action_request(15, 2ULL);
        if (r6) {
          r6->data.has_value = true;
          r6->data.value.tag = MOCK_ACTION_DATA_SCROLL_HINT;
          r6->data.value.scroll_hint = 1;
          a->on_action(r6, a->action_ctx);
        }
      }

      """
    }

    private static func adapterCommonHelpers(config: MockDylibConfig) -> String {
      let emitBlock =
        config.emitSampleActionsOnUpdate
        ? """
          if (a && a->on_action && !a->fired_actions) {
            a->fired_actions = 1;
            emit_sample_actions(a);
          }
        """
        : ""
      let freeActionBlock =
        config.fireActionOnFree
        ? """
          if (a && a->on_action) {
            mock_action_request *rf = alloc_action_request(0, 99ULL);
            if (rf) a->on_action(rf, a->action_ctx);
          }
        """
        : ""
      let sleepBlock =
        config.sleepOnFreeMs > 0
        ? "usleep(\(config.sleepOnFreeMs * 1000));"
        : ""
      return """
        static void run_update_common(mock_adapter *a, tree_factory_fn f, void *ctx) {
          if (atomic_fetch_add(&g_in_native_op, 1) != 0) append_log("CONCURRENT_RACE");
          if (a->activate && ++a->attempts <= 2) {
            if (a->attempts == 2) {
              void *full = a->activate(a->activation_ctx);
              if (full) accesskit_tree_update_free(full);
            }
            atomic_fetch_sub(&g_in_native_op, 1);
            return;
          }
          void *upd = f ? f(ctx) : NULL;
          if (upd) accesskit_tree_update_free(upd);
          \(emitBlock)
          atomic_fetch_sub(&g_in_native_op, 1);
        }

        static void free_common(mock_adapter *a) {
          if (atomic_fetch_add(&g_in_native_op, 1) != 0) append_log("CONCURRENT_RACE");
          append_log("ADAPTER_FREE_START");
          \(sleepBlock)
          \(freeActionBlock)
          atomic_fetch_sub(&g_live_adapters, 1);
          int allocs = atomic_load(&g_actions_allocated);
          int frees = atomic_load(&g_actions_freed);
          char buf[128];
          snprintf(buf, sizeof(buf), "ACTION_LEAK_CHECK allocated=%d freed=%d", allocs, frees);
          append_log(buf);
          if (allocs != frees) append_log("ACTION_LEAK");
          append_log("ADAPTER_FREE");
          append_log("ADAPTER_FREE_DONE");
          retired_ctx = a->action_ctx;
          free(a);
          atomic_fetch_sub(&g_in_native_op, 1);
        }

        __attribute__((destructor)) static void mock_destructor(void) {
          append_log("DYLIB_UNLOAD");
        }

        """
    }

    private static func initActivationBlock(invokeInitTwice: Bool) -> String {
      let secondInit =
        invokeInitTwice
        ? """
          if (init_fn) {
            void *u2 = init_fn(init_ctx);
            if (u2) {
              append_log("INIT_BUILD_2_NONNIL");
              accesskit_tree_update_free(u2);
            } else {
              append_log("INIT_BUILD_2_NIL");
            }
          }
        """
        : ""
      return """
        static void run_init_activation(tree_factory_fn init_fn, void *init_ctx) {
          if (init_fn) {
            void *u = init_fn(init_ctx);
            if (u) {
              append_log("INIT_BUILD_1_OK");
              accesskit_tree_update_free(u);
            } else {
              append_log("INIT_BUILD_1_NIL");
            }
          }
          \(secondInit)
        }

        """
    }

    private static func activation(_ config: MockDylibConfig) -> String {
      let setup =
        config.delayedActivation
        ? "a->activate = init_fn; a->activation_ctx = init_ctx;"
        : "run_init_activation(init_fn, init_ctx);"
      guard config.fireRetiredActionOnReopen else { return setup }
      return setup + """
        if (retired_ctx) {
          mock_action_request *req = alloc_action_request(0, 42ULL);
          act_fn(req, retired_ctx);
        }
        """
    }

    private static func macOSPlatformFunctions(config: MockDylibConfig) -> String {
      let macRaise =
        config.includeQueuedRaise
        ? """
        void accesskit_macos_queued_events_raise(void *ev) {
          append_log("RAISE_EVENTS");
          free(ev);
        }
        """
        : ""
      return initActivationBlock(invokeInitTwice: config.invokeInitTwice)
        + """
        #ifdef __APPLE__
        void *accesskit_macos_subclassing_adapter_for_window(
          void *win, tree_factory_fn init_fn, void *init_ctx, action_fn act_fn, void *act_ctx
        ) {
          if (!win) return NULL;
          if (atomic_fetch_add(&g_in_native_op, 1) != 0) append_log("CONCURRENT_RACE");
          if (atomic_fetch_add(&g_live_adapters, 1) != 0) append_log("DOUBLE_SUBCLASS");
          mock_adapter *a = (mock_adapter *)calloc(1, sizeof(mock_adapter));
          if (!a) {
            atomic_fetch_sub(&g_live_adapters, 1);
            atomic_fetch_sub(&g_in_native_op, 1);
            return NULL;
          }
          a->on_action = act_fn;
          a->action_ctx = act_ctx;
          \(activation(config))
          append_log("ADAPTER_NEW");
          atomic_fetch_sub(&g_in_native_op, 1);
          return a;
        }
        void *accesskit_macos_subclassing_adapter_update_if_active(
          void *ad, tree_factory_fn f, void *ctx
        ) {
          run_update_common((mock_adapter *)ad, f, ctx);
          return malloc(16);
        }
        void *accesskit_macos_subclassing_adapter_update_view_focus_state(void *ad, bool f) {
          append_log(f ? "FOCUS_ON" : "FOCUS_OFF");
          return malloc(16);
        }
        void accesskit_macos_subclassing_adapter_free(void *ad) {
          free_common((mock_adapter *)ad);
        }
        \(macRaise)
        #endif

        """
    }

    private static func linuxPlatformFunctions(config: MockDylibConfig) -> String {
      _ = config
      return """
        #ifdef __linux__
        void *accesskit_unix_adapter_new(
          tree_factory_fn init_fn, void *init_ctx,
          action_fn act_fn, void *act_ctx,
          deact_fn de_fn, void *de_ctx
        ) {
          (void)de_fn; (void)de_ctx;
          if (atomic_fetch_add(&g_in_native_op, 1) != 0) append_log("CONCURRENT_RACE");
          if (atomic_fetch_add(&g_live_adapters, 1) != 0) append_log("DOUBLE_SUBCLASS");
          mock_adapter *a = (mock_adapter *)calloc(1, sizeof(mock_adapter));
          if (!a) {
            atomic_fetch_sub(&g_live_adapters, 1);
            atomic_fetch_sub(&g_in_native_op, 1);
            return NULL;
          }
          a->on_action = act_fn;
          a->action_ctx = act_ctx;
          \(activation(config))
          append_log("ADAPTER_NEW");
          atomic_fetch_sub(&g_in_native_op, 1);
          return a;
        }
        void accesskit_unix_adapter_update_if_active(void *ad, tree_factory_fn f, void *ctx) {
          run_update_common((mock_adapter *)ad, f, ctx);
        }
        void accesskit_unix_adapter_update_window_focus_state(void *ad, bool f) {
          append_log(f ? "FOCUS_ON" : "FOCUS_OFF");
        }
        void accesskit_unix_adapter_set_root_window_bounds(void *ad, mock_rect o, mock_rect i) {
          append_log("SET_BOUNDS");
        }
        void accesskit_unix_adapter_free(void *ad) { free_common((mock_adapter *)ad); }
        #endif

        """
    }
  }
#endif
