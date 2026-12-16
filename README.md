# umicat AI service — iOS SDK

A thin Swift client for a [umicat](https://umicat.ai) **AI service**: a game you
build in iOS calls a character that talks and acts, over HTTPS, without shipping
a model key. The token the app holds works only for your one service and lasts
~15 minutes.

On iOS the sign-in proves the caller is *your* app, on a genuine device, with
**App Attest** over a server-issued nonce. Nothing secret lives in the binary,
so this SDK is open source (MIT) with no loss of safety — the defence is
server-side and hardware-backed (ADR-071).

## Install

Swift Package Manager — in Xcode, *File → Add Package Dependencies…*, or in
`Package.swift`:

```swift
.package(url: "https://github.com/colorface-inc/umicat-ios-sdk", from: "0.1.0")
```

App Attest needs the **App Attest capability** in your target (Signing &
Capabilities → + Capability → App Attest), a real device (it is unsupported on
the simulator), and your project's **Team ID + Bundle ID** entered in umicat's
Dashboard → App access.

## Use

```swift
import UmicatAI

let ai = UmicatAI(projectId: "your-service-id")

let reply = try await ai.act(ActRequest(
    playbook: "suspect",
    observation: .object(["room": .string("lobby")]),
    history: [UmicatMessage(from: "player", text: "Where were you?")],
    actions: [UmicatActionDef(name: "confess", description: "Admit the truth",
                              args: ["to": "string"])]
))

print(reply.say ?? "")           // what the character says
for action in reply.do ?? [] {   // what it chose — your code validates each one
    // the AI proposes, your game decides
}
```

A **task** is one of the app's one-shot text jobs — name an item, classify what
the player typed. The prompt is a file in your AI service project
(`public/tasks/<name>.md`); the app sends its name and its variables:

```swift
let out = try await ai.task("name_item", variables: ["rarity": "rare", "level": 12, "theme": "frost"])
if out.ok { label.text = out.text }
```

A value that does not fit what the task declares throws, naming the variable.
See [Tasks](https://docs.umicat.ai/en/docs/ai-service/tasks).

`complete` sends a prompt written in the app. A released app is refused (403)
unless the project's owner turned on *Accept prompts written in the game*; it
always works in a developer session:

```swift
let out = try await ai.complete(CompleteRequest(prompt: "A gruff innkeeper greets a stranger."))
```

Sign-in and renewal are automatic: the first call signs in, and a `401` signs
in again with a fresh attestation and retries once.

## When it refuses

Every failure is a `UmicatError` with a `.code`, the HTTP `.status`, and the
service's `.message`. Treat `.paymentRequired` and `.rateLimited` as "the
character is quiet for now", never a crash.

| code | status | meaning |
| --- | --- | --- |
| `.unauthorized` | 401 | token/attestation refused (already retried once) |
| `.paymentRequired` | 402 | the developer's budget or credits are out |
| `.forbidden` | 403 | app access off, or the device failed attestation |
| `.notFound` | 404 | no such service, or the playbook isn't in the release |
| `.conflict` | 409 | nothing released yet, or a nonce was reused |
| `.rateLimited` | 429 | back off |
| `.upstream` | 502 | the developer's model key/provider was refused |

## Developing without App Attest

App Attest can't run on the simulator. For development, set a
[umicat personal access token](https://umicat.ai) (Settings → Access tokens) —
for the project's owner or collaborators only — and sign-in uses `/dev/session`
instead:

```swift
ai.devToken = ProcessInfo.processInfo.environment["UMICAT_DEV_TOKEN"]
ai.useDrafts = true     // call the unreleased playbooks in your workspace
ai.fakeReplies = true   // a made-up reply, no model call, never billed
```

Never ship a dev token in a release build — it is your account.

For any other engine, the [HTTP API](https://docs.umicat.ai/en/docs/ai-service/api)
is the whole interface.
