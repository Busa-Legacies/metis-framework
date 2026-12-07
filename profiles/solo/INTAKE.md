# Intake: solo profile

A 15-minute conversation before setup. Each answer fills one field of `answers.json`,
which `init/metis-init` turns into the person's workspace. Ask in plain words; the field
name is for whoever types the file.

## About them
| Ask | Field |
|---|---|
| What's your full name, and what should the assistant call you? | `full_name`, `first_name` |
| Which pronouns should the assistant use for you? | `pronouns` (he / she / they) |
| What do you do? List each role or business in one line. | `roles` |
| In a sentence: what do you want this workspace to help with? | `uses` |

## Their setup
| Ask | Field |
|---|---|
| What's your GitHub username? (Make a free account first if needed.) | not in the file: used for the invite |
| Do you use a Mac? (The installer is Mac only for now.) Which assistant plan do you have: ChatGPT, Claude, or both? | decides whether this profile fits; both apps are installed either way |
| Who helps you with setup and is an admin on the repo? | `admin` |
| Does another assistant system share lessons with yours? | `boundary_line` |

## What goes in it (packs)
| Ask | Pack |
|---|---|
| Do you buy, hold, or analyse property deals? | `real-estate` |
| Do you want help with personal paperwork, bills, schedules? | `personal-admin` |
| Are you new to these tools and want a guided first week? | `learning` |
| Will you use it for work at a company that owns its own information? | `confidential-org`: also ask the company name, a short name, your role, and what counts as confidential there (processes, designs, pricing). Their permission is recorded on setup day, before any company file is saved. |

## Measure the setup
Note the time at the start of this intake and when the assistant gives its first
"good morning" brief. Intake to first brief is the beta's main number (target: under 30 minutes).
