---
name: "typescript"
display_name: "TypeScript 类型纪律（TypeScript）"
description: "读或改 .ts / .tsx 时的类型纪律：判别联合、类型窄化、品牌类型、边界校验、避免可选字段袋。当用户说「TypeScript 怎么写」「加个类型」「判别联合」「类型太松」或要改 .ts / .tsx 时使用。不适用于纯视觉层面的前端问题（用 writing）。"
user-invocable: true
knowledge_boundary: "不追踪版本（跨版本稳定规则集；版本相关变化需查官方文档）"
---

# TypeScript best practices

Apply the **principles** skill's `type-system-discipline` entry first.

## 知识边界（版本）

本技能记录的是**跨版本稳定的类型纪律**（判别联合、品牌类型、边界校验等），**不按 TypeScript 版本切片，也不追踪新增/弃用的语法与配置项**。

- 因此**没有版本门控**可参照；不要假设这里的规则覆盖了所用版本的全部特性。
- 当需求涉及版本相关的语法或配置（新增编译选项、被弃用的配置项、类型定义变化），**告警并提示以项目 `tsconfig.json` 与所用 TypeScript 版本的官方类型定义为准**，不要按旧规则推断。
- 版本可从 `package.json` 的 `typescript` 依赖读取；未声明时不做版本判定。

| Rule | Summary |
|------|---------|
| Discriminated unions | Model variants with a `kind` literal discriminant so impossible states can't be represented. No optional-field bags. |
| Branded types | Brand primitives with `& { readonly __brand: "X" }` so they can't be mixed up. Validate once at the boundary. A brand comes from a verifying type guard (`input is AgentId`), never from `as`. |
| Constructive modeling | Build the shape so the illegal value can't be constructed. `[T, ...T[]]` for non-empty, `[T, T][]` for even length, `start` plus `duration` for a range. Not a runtime guard, not a wish for refinement types. |
| Simplest total type | Keep `T[]` while every operation on it stays total. Strengthen to `NonEmpty<T>` only where the loose type forces `!`, a cast, or a "should never happen" throw. |
| `unknown` over `any` | External data is `unknown`. |
| Schemas before guards | Before hand-writing a property-by-property type guard, use the repository's runtime schema library and infer the type from the schema, such as `z.infer`. |
| No `as` casts | Every `as` is a runtime crash waiting. Cast only after validation. |
| Narrowing hierarchy | Discriminant switch > `in` operator > `typeof`/`instanceof` > user-defined type guard > `as`. |
| Type guards | Must verify the claim. A lying guard is worse than `as` because the bug hides behind a name that says it's safe. Name them `isX` or `hasX`. |
| Exhaustiveness | Inline `const _exhaustive: never = x;` in default arms so the compiler errors when a new variant is added. |
| `satisfies` over `as` | Validates the value without widening literal types. |
| Boundary validation | Parse where data crosses in, into a named domain type. `Record<string, unknown>` (however spelled) stops at that parse. Trust types inside. See the **principles** skill's `boundary-discipline` entry. |
| Schema-derived types | Reach for `Pick`/`Omit`/`Parameters`/`ReturnType`/`Awaited`/`typeof` before declaring a new interface. |
| Object args | Pass objects, not positional, so argument order is self-documenting. Skip on hot paths (per-frame render, tokenizers, parsers). |
| Real tests | Don't mock what you can run. Prefer the framework's real test primitives with leak/disposable checks, and verify UI in a running build. Mock only what you can't run locally. |
| Structured telemetry | Prefer structured logger diagnostics with enough context to debug from an id. No `console.log` in shipped code. |

Examples: `references/patterns.md`.
