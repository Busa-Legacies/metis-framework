# Setting up your workspace

About 20 minutes. {{admin}} can do this with you in person or on a call.

## Before you start: accounts
| Account | Why | Status |
|---|---|---|
| ChatGPT (paid) | Runs Codex, your main assistant for now | You have this |
| GitHub (free) | Stores your workspace safely and keeps its history | Create one at github.com/signup, then send {{admin}} your username |
| Claude (Pro or Max) | A second assistant, Claude, in the Claude app | Optional. Add it later if you want it |

**One setting to check in ChatGPT:** Settings, then Data Controls, then turn off "Improve the model for everyone". That keeps your work out of OpenAI's training. Do the same in Claude (Settings, then Privacy) when you add it.

## Step 1: run the setup (one time)
1. {{admin}} adds your GitHub username to the workspace. You'll get an email invitation: click Accept.
2. {{admin}} sends you the file `bootstrap.sh` (by AirDrop or email). Save it to Downloads.
3. Open **Terminal** (press Command and Space, type Terminal, press Return).
4. Type this and press Return:
   ```
   bash ~/Downloads/bootstrap.sh
   ```
5. Follow anything marked **YOUR TURN**. It may ask for your Mac password; when you type it, no characters appear on screen. That's normal.
6. If it stops after installing Apple's tools, run the same line again. It picks up where it left off.

When it finishes, it says how many checks passed (5 of 5 means you're set).

## Step 2: open the assistant
1. Open the **ChatGPT** app, sign in, and switch to **Codex** (Codex now lives inside ChatGPT). Click **New chat**, choose your workspace folder, and pick **Local**, not Cloud.
2. Open the folder **{{repo}}** in your home folder.
3. Type: **good morning**

## Optional: add Claude
Claude is a second assistant. It's already installed and reads the same rules as Codex, so you can add it any time without changing anything else.
1. Sign up for Claude Pro at claude.ai (it's a paid plan).
2. Open the **Claude** app, sign in, and click the **Code** tab.
3. Open the same **{{repo}}** folder and type: **good morning**

Use whichever assistant you like for a given job. Both save to the same place.

## Every day
- Start: "good morning" gets you a short brief and today's top 3.
- Ask for anything in plain English: "summarize this PDF", "build a deal model for 123 Main St", "draft a reply to the lender".
- Finish: "wrap up". It saves everything and tells you what's next.

## If something goes wrong
- Run `bash ~/{{repo}}/setup/bootstrap.sh` again. It's safe to repeat.
- Still stuck? Text {{admin}} a screenshot.
