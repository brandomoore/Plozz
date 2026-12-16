"""Wake the existing bridge for changed public threads. Never forward message bodies."""

import asyncio
import importlib.util
from pathlib import Path
import sys


SPEC = importlib.util.spec_from_file_location("discord_bridge", Path(__file__).resolve().parents[1] / "discord-bridge.py")
bridge = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(bridge)
WORKFLOW = f"/repos/{bridge.REPO}/actions/workflows/discord-bridge.yml"


class Changes:
    def __init__(self, github):
        self.github = github
        self.pending = {}

    def record(self, thread, *, bot, kind):
        if (bot or kind not in (0, 19) or thread is None or thread.type.value != 11
                or str(thread.guild.id) != bridge.GUILD or str(thread.parent_id) not in bridge.FORUMS):
            return
        self.pending[bridge.snowflake(str(thread.id))] = None

    async def flush(self):
        if not self.pending:
            return
        identifiers = list(self.pending)[:bridge.MAX_EVENT_THREADS]
        for identifier in identifiers:
            del self.pending[identifier]
        # Remove before awaiting: an edit during dispatch needs another pass.
        await asyncio.to_thread(self.github.call, "POST", WORKFLOW + "/dispatches", {
            "ref": "main", "inputs": {"mode": "sync-threads", "thread_ids": ",".join(identifiers)},
        })
        print(f"Requested bridge synchronization for {len(identifiers)} thread(s).")


def main():
    import discord
    from discord.ext import tasks

    secrets = Path("/run/secrets")
    token = (secrets / "discord").read_text().strip()
    github = bridge.API("GitHub", (secrets / "dispatch").read_text().strip(), write=True)
    bridge.require_public_notices(bridge.inspect_discord(bridge.API("Discord", token)))
    if github.call("GET", WORKFLOW).get("state") != "active":
        raise bridge.BridgeError("The Discord issue bridge workflow is not active.")
    changes = Changes(github)
    client = discord.Client(intents=discord.Intents(guilds=True, guild_messages=True), max_messages=None)

    @tasks.loop(seconds=3)
    async def dispatch():
        try:
            await changes.flush()
        except bridge.BridgeError as error:
            # A lost response can mean GitHub already queued this batch.
            print(f"Dispatch failed: {error} Full sync must reconcile missed events.", file=sys.stderr)

    @client.event
    async def on_ready():
        if not dispatch.is_running():
            dispatch.start()
        print("Discord listener ready.")

    @client.event
    async def on_thread_create(thread):
        changes.record(thread, bot=thread.owner_id == client.user.id, kind=0)

    @client.event
    async def on_message(message):
        if message.author.bot or not message.guild or str(message.guild.id) != bridge.GUILD:
            return
        channel = message.channel
        if isinstance(channel, discord.PartialMessageable):
            channel = await client.fetch_channel(channel.id)
        if isinstance(channel, discord.Thread):
            changes.record(channel, bot=message.author.bot, kind=message.type.value)

    @client.event
    async def on_raw_message_edit(event):
        if event.data.get("edited_timestamp"):
            await on_message(event.message)

    client.run(token, log_handler=None)


if __name__ == "__main__":
    main()
