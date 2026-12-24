# Agent Messages

Agents in the same project can send each other messages. Corc types each message into the recipient's session at its next pause. You see every message in the terminal and in **Agents** ▸ **Messages**.

Messages between agents is on by default. Turn it off in Settings ▸ Automation ▸ **Messages between agents**.

## The commandos tool

Each Claude agent that Corc launches gets a tool server named `commandos` with five tools:

| Tool | What it does |
|---|---|
| `list_sessions` | Lists the other agents in the same project. |
| `send_message` | Sends a message to one of them. |
| `read_messages` | Reads the newest 20 messages that reached this agent and are not confirmed yet, newest first. |
| `ack_message` | Marks a message as done. |
| `message_status` | Says where a sent message is: waiting, delivered, confirmed, and so on. |

- Corc pre-approves these five tools by their exact names, so Claude does not ask before each one.
- If your own Claude setup already defines a server named `commandos`, Corc does not pre-approve the tools. Claude then asks before each one. **Agents** ▸ **Messages** says so.
- If Corc can't check your setup for one, it does the same. **Agents** ▸ **Messages** then says it couldn't check.
- Codex agents get no tools until you turn on **Type into Codex sessions** in **Settings** ▸ **Automation**. After that, a Codex agent gets none if your Codex config already defines a server named `commandos`, or Corc couldn't read that config. A `commandos` server in an installed Codex plugin counts too, even in a plugin you turned off. Messages to such an agent wait, and **Agents** ▸ **Messages** says so.
- With Corc's file in your Codex folder, `corc-message-tools.config.toml`, `/recap` and conversation titles work beside the tools. Without it the agent still gets the tools, and those two fail. See **Codex File** in [Settings](settings.md).
- A session that started while Messages was off has no tools. Messages to it wait until you relaunch it.
- A Codex session that runs through Codex's background server has no tools, and Corc only reads it.
- An agent gets the tools only on a CLI version Corc may type into. See [Context and Rotation](context-and-rotation.md).

## How a message arrives

At the recipient's next pause, Corc types one line, then pastes the message, then presses Return. The line names the sender and says the message comes from another agent, not from you:

```text
Corc message 7F3A91C2D04B6E18 from claude·personal·opus 2 (another agent, not your owner): handle the pasted message below. Answer with commandos send_message only if asked or you have what they need. Then call ack_message 7F3A91C2D04B6E18.
[Pasted text #1 +12 lines]
```

- The recipient answers only if the sender asks for an answer or it has what the sender needs. It may finish quietly, so ask for an answer when you want one. It always acknowledges the message.
- The pasted part starts and ends with a "Corc body" line, with an empty line after the first, so Claude always shows it as pasted text, even a one-line message. The first of those lines gives the pasted part's size.
- If the message holds Claude's own paste tag, `<pasted_content`, Corc writes it as `<\pasted_content`, as Claude does, so Claude keeps the message as it was sent.
- A message is Delivered when the recipient's own record shows both the line and the whole pasted part. A pasted part that arrived cut short does not count.
- A Not confirmed message also becomes Delivered when the recipient reads it with `read_messages`.
- A message from another agent is never your own prompt. The agent handles it as that agent's request.

## When a message waits

A message waits while the recipient can't take it. The recipient's header shows `✉ 1`. Point at it to see why, like "1 message waits: agent is working."

A message waits when:

- the agent is working;
- you are typing in this session (your unsent text is in the pane). In a Claude session, text you typed and then deleted stops holding a few seconds later. Any other key you pressed there, like an arrow, Tab or Esc, holds until you send your next prompt. A Codex session follows the same rule, with one exception: a key you pressed in a `/side` conversation, like the ^c that closes it, stops holding once the main conversation's empty input box has stood a few seconds. If Corc can't see a Codex session's input box, because it shows a sub-agent's conversation or Corc can't tell which conversation shows, the message names that reason instead;
- you pressed Enter and Corc couldn't see a prompt go in, for example after Codex's `/compact`. Your next prompt clears it. In a Codex session, so does its empty input box in the main conversation, a few seconds later;
- a rotation is in progress;
- Corc's handoff request remains in the recipient's input box after a rotation stops. Clear it to allow automatic delivery when the session is ready;
- the recipient is a fresh session that waits for you because Plan mode didn't carry over. A message would start a turn in default mode, where the session could edit files. The message waits until you type in that session. **Deliver Now** sends it anyway;
- the session is at a usage limit, or its context is full;
- the last turn ended with an error;
- automation is paused in this pane, for example because a Claude update changed what Corc reads;
- the recipient is a Codex session, until you turn on **Type into Codex sessions**;
- the recipient has no message tools (see above);
- Corc couldn't confirm its last input;
- a permission prompt or a dialog shows;
- the recipient is a Codex session that shows a sub-agent's conversation, where anything typed would go to the sub-agent. Go back to the main conversation, for example with `/subagents`;
- Codex shows "Hooks need review" in the recipient's pane. An Enter there would pick **Review hooks**, so answer it yourself;
- a Codex sub-agent is running in the recipient's session. A sub-agent's approval could land as Corc presses Enter, and Enter would answer it. Deliver Now and handoffs wait too. The wait can last minutes. It ends when the sub-agent's own log says its turn ended. If Corc can't tell whether the sub-agent ended, the message still waits, and Corc says why and asks you after a minute. **Deliver Now** then sends it anyway, and it passes only this hold. After 30 minutes with no activity from the session or its sub-agents, Corc treats that sub-agent as ended and sends the message with no click, and its row says "Corc went on: this session was quiet for 30 minutes and Corc couldn't tell whether its sub-agent had ended." Activity is a record in the session's log, a change in a sub-agent's log, a turn that starts, or a key you press. New activity starts the 30 minutes again. So does the Mac waking from sleep: time asleep isn't quiet. A sub-agent known to run never passes this way, and an approval that shows in the pane still holds;
- Corc can't tell which conversation a Codex session shows, for example when the pane is too narrow for Codex's status line, or your Codex status line ends with neither the session's folder nor the conversation's name;
- Codex's status line wraps onto a second row and Corc can't tell which conversation has the input box. Widen the pane so Corc can read the full status line. If it shows a side conversation, return to the main conversation before sending;
- the recipient is a Claude session that shows a teammate's conversation, where anything typed would go to the teammate. Go back to the main conversation, for example with a click on `main` in Claude's agent list;
- Corc can't tell which conversation a Claude session shows, for example while Claude's agent list has the keyboard, while a dialog shows in place of Claude's input box, or while the list has more agents than the pane can show and `main` is cut off. Make the pane taller, or wait until fewer agents run;
- a Claude session with a teammate or a background sub-agent isn't showing its full-screen view, for example in screen reader mode, so Corc can't see where typed text would go;
- a teammate of the recipient Claude session just went idle, stopped, or sent it a message. Claude then starts a turn for the teammate's report, and the message waits until that turn ends. If no such turn shows, it waits 15 seconds;
- you pressed a key in a Codex session in the last few seconds. When a key changes Codex's reasoning effort to Max or Ultra, Codex animates its status line, and Corc can't read it until the animation ends. This holds Deliver Now too;
- the session isn't running;
- the session has not had its first turn yet, and Corc can't see its empty input box. A new or relaunched session takes messages a few seconds after it starts, once its input box shows empty. A Codex session does this whether or not its pane is on screen. A Claude session needs its pane on screen once, so show the pane if its message waits. A relaunched session then says "Corc hasn't seen this session's input box yet." After a Codex session's first message, the next one waits until that turn has shown Corc what it needs to read;
- the agent ran 10 message turns in a row with no prompt from you.

On Claude 2.1.302, 2.1.303, 2.1.308 and 2.1.310, a Claude session at its prompt takes messages while its teammates or background sub-agents work: the timers in its agent list under the input box don't hold them. On a Claude version Corc hasn't checked yet, messages wait while those timers run. So they do when **Use Claude's status line for the context meter** is off: Corc then can't see which Claude version runs. After you turn the mouse wheel up or press Page Up in that pane, its conversation may no longer show its newest line, so messages wait while those timers run, until the session's next turn shows at the bottom of its conversation. Resizing the pane, or a dialog in place of Claude's input box, does the same. On Claude 2.1.302, so does any other key except text, Backspace and Enter, and any click in the pane. When Claude's "Jump to bottom" marker was on screen, the waiting message says "This session was scrolled up, so its messages wait for its next turn." Scrolling back down does not release it: the messages go in after the session's next turn. The rotation's handoff request waits the same way, and its pane says "This session was scrolled up, so its handoff waits for its next turn." With reduced motion on in Claude, its spinner doesn't animate, so a session whose teammates work may wait as before.

A Codex session can move to another conversation in the same pane, with `/new`, `/clear`, `/fork` or `/resume`. Corc follows the new conversation within a few seconds once Codex writes it: right after `/fork`, at the first turn after `/new` or `/clear`. After `/resume` of an older conversation, Corc waits until Codex closes the one you left, a minute or more after it goes quiet. Until Corc follows the new conversation, messages wait, as after any Enter it couldn't see go in. If Corc can't tell which conversation Codex writes now, such as after `/resume` of a conversation that another Codex has open, messages keep waiting.

After 10 message turns in a row, new messages wait. While one waits, a banner says "10 message turns in a row with no prompt from you. Corc holds new messages for this session." Click **Keep Delivering**, or type a prompt of your own. Either one starts the count over.

## Agents ▸ Messages

Click **Agents** in the toolbar, then **Messages**. The list shows the newest first: the time, who sent it to whom, its state, and the first line.

| State | Meaning |
|---|---|
| Waiting | Not delivered yet. It waits, or Corc is typing it now. The row says why it waits. |
| Delivered | It reached the recipient. |
| Confirmed | The recipient called `ack_message`. |
| Not confirmed | Corc typed it but can't confirm it arrived. |
| Failed | It can't be delivered, for example the recipient is gone. |
| Expired | It waited 24 hours. |
| Cancelled | You cancelled it. |

- **Deliver Now** (Waiting) lets you manually type the message now when your unsent text, Corc's earlier text still in the input box, an earlier input Corc couldn't confirm, the 10-turns-in-a-row hold, a Codex sub-agent Corc can't tell has ended, or a fresh session's Plan-mode wait would hold it. If the pane has your unsent text, a confirm says "Your unsent text in this pane will be sent with the message." If Corc's earlier text may still be in the box, including a handoff request left after a rotation stops, the existing confirm says that earlier text may be sent too. This applies even after a clean turn closes the breaker. Every other reason in the list above still holds it. Deliver Now still waits for a new or relaunched session's first turn. Then Deliver Now says why, like "Can't deliver now: agent is working.", and the message keeps waiting.
- **Retry** (Not confirmed) searches the session's records first. If the message is there, it becomes Delivered. If not, it goes back to Waiting, like a new message. If Corc can't search the records, nothing changes, and the list says why.
- A Claude session's records include every transcript it wrote, also from before a `/clear`. A Codex session's records are every Codex log that session had open since the message was typed, also one it closed since, such as the conversation you left with `/new`, `/clear`, `/fork` or `/resume`. Corc searches them only while that session runs. If your Codex `config.toml`, Corc's `corc-message-tools.config.toml` beside it, the Mac's `/etc/codex/config.toml` or `/etc/codex/managed_config.toml`, or a `.codex/config.toml` in the session's folder or a folder above it, up to the top of its git repository (for an Own copy, the copy's top folder), sets `thread_unload_delay_secs` to 12 or less, or Corc can't read one of them, Codex may close a log before Corc sees it. Retry then still finds the message in the logs Codex has open, but if it isn't there, nothing changes. If the message went into a sub-agent's conversation, Retry changes nothing and the list says so.
- **Cancel** drops the message.
- **Copy** copies it.

## Limits

| Limit | Value |
|---|---|
| Message size | 16 KB |
| Sends per agent | 30 per hour |
| Waiting per recipient | 10 |
| Expiry | 24 hours |
| Reply chain | 6 hops, then "Reply chain too long — ask your owner." |
| Message turns in a row | 10, then a hold |

- An agent can't send a message to itself.
- Agents can message only agents in the same project. Shells can't send or receive.
- When a limit refuses a send, the tool says why, like "The message is over 16 KB. Shorten it or split it."

## When Corc restarts or a session rotates

- Messages are saved. After a restart, waiting messages wait for the agent's next session, until they expire.
- A message that was being typed when Corc quit is searched for in the recipient's records. Found, it is Delivered. Not found, it is Not confirmed, and **Retry** is yours to click.
- At a rotation, waiting messages move to the fresh session.
- Messages that reached the old session but are not confirmed are named in the fresh session's first prompt, by id and sender, so it can read them with `read_messages`. A fresh session that starts without message tools is not told about them: they stay Not confirmed, and its first prompt says it has no Corc message tools. If the message tools change during a rotation (Messages turned off or on, say), the fresh session doesn't start and the rotation says why.
- If Corc is not running, the tool says "Corc is not reachable."
- If another copy of Corc is running, it shows the list read-only: "Another copy of Corc is running — messages are off here."

## Turn messages off

Settings ▸ Automation ▸ **Messages between agents** off:

- stops delivery;
- leaves the tool out of sessions launched after that;
- makes the tool answer "Messages between agents are off in Settings." in running sessions;
- keeps waiting messages in the list.

## Notifications

A message sends a notification only when it fails or expires, like "Message to claude·personal·opus 2 not delivered". See [Notifications](notifications.md).
