# Portage for Hermes Agent

Adds `portage mcp` to [Hermes Agent](https://github.com/NousResearch/hermes-agent): search stores, price a checkout, and buy after you approve. This package holds no code. It only tells Hermes to start the `portage` CLI you installed.

Written from Hermes's documentation and source, and not yet tried in a live Hermes install.

## Before you enable it

```bash
brew install tomtom87/portage/portage   # or: gem install portage-cli (0.14.0 or newer)
portage setup                           # run this yourself, in a terminal
```

## What it does on your machine

- Runs `portage mcp`, a local process, with your `PATH` and `HOME`.
- `portage` calls online stores and search services, and can open your browser for a checkout.
- It reads and writes `~/.portage/`: your settings, shipping address, search keys, spending policy, quotes and history. A payment method is used only if you set one up.
- Some optional features send data to the services you configure. See the [security notes](https://portage.readthedocs.io/en/latest/security/).

Spending limits and purchase approval are Portage's. By default the agent passes your yes on to Portage; `portage policy set --require-approval person` makes you type it in your own terminal instead. More in the [Hermes guide](https://portage.readthedocs.io/en/latest/skills/hermes/).
