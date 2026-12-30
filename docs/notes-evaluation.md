# How right the meeting notes are

Measured on December 26, 2026 on an M5 Pro with 48 GB, while other work ran on the same Mac. Times are therefore upper bounds. Transcripts are the human ones, not what Sotto's speech model heard, except where it says "heard" (the summary paragraph): recognition mistakes come on top.

## What is compared

- **0.3**: one free summary by the cleanup model (Qwen3.5 4B).
- **Checked**: candidates from a free summary and from readings with line numbers. Each is held to the rules (`NotesWriter.check` on top of `AskCheck`) and to a second look. What nearly holds goes to "Not sure" and is not counted here.

## Data

- **Ten made-up calls** (`NotesSample.swift`), right notes written first: five for tuning, five "final". The final ones were looked at once during the work, to find why a decision went missing. They are no longer untouched.
- **AMI minutes** (CC BY 4.0): 15 development meetings, and 12 test meetings that were used for nothing but these numbers. `scripts/notes_eval_prepare.py` prepares them.

## Five final calls (34 things to find, 20 traps, 9 dates)

| | found | traps taken | right dates | repeats | seconds each |
| --- | --- | --- | --- | --- | --- |
| 0.3, Qwen 4B | 31 | 4 | 0 | 5 | 5 |
| checked, Qwen 4B | 28 | 1 | 7 | 4 | 13 |
| checked, Gemma E4B | 29 | 3 | 7 | 4 | 14 |
| checked, Gemma 26B | 30 | 0 | 7 | 1 | 14 |

The two dates counted as missing were said in words ("Friday, the eleventh") and are right. Three of the four traps of 0.3 are "decided not to ... yet" under Decisions, which one may also let pass. A trap is a maybe called decided, a task that was done already, or somebody else's task.

## Twelve AMI test meetings (median 4,800 words)

| | right, by hand (20 lines each, blind) | tasks right | decisions right | human decisions found | human tasks found | lines shown | tasks written | seconds each |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 0.3, Qwen 4B | 8 of 20 | 1 of 10 | 7 of 10 | 22 of 62 | 1 of 18 | 17 | 66 | 16 |
| checked, Qwen 4B | 8 of 20 | 2 of 10 | 6 of 10 | 23 of 62 | 2 of 18 | 18 | 45 | 67 |
| checked, Gemma 26B | 16 of 20 | 9 of 10 | 7 of 10 | 15 of 62 | 1 of 18 | 12 | 12 | 61 |

- "Right" means: said, by the right person, really settled, and still to do. Marked by one person who could not see the method. The difference in tasks (9 against 1 of 10) is far outside chance; the one in decisions is not.
- "Found" is judged by Qwen3.5 9B, which agreed with 36 pairs marked by hand on 86% (kappa 0.67). It is hard on short wording. 15 against 22 of 62 can be chance (p about 0.2).
- No local model was a usable judge of whether a line is backed: kappa 0.13 for the 9B and 0.51 for the 26B, which also writes. That is why it was done by hand.

## What follows

- With the small model, checked notes are not better than 0.3. They stay off by default.
- With Gemma 26B they are fewer and far more often right. Choosing that model turns them on.
- Memory: 4.5 GB at most for the 4B, 5.9 for the E4B, 15.4 on the calls and 17.8 on the long meetings for the 26B, on top of the 4B that stays for dictation. The 26B is only loaded with about 21 GB to spare and no call running.
- The whole way in the app with the real 26B (`--selftest --notes-model-path`, AMI ES2011b, 4,531 words, 26 minutes): loaded after 8 s, notes after 62 s (Release, one run on a shared Mac), 19.0 GB at most with the 4B beside it, back to 2.6 GB a minute after the notes. Until 0.4 emptied MLX's cache on unloading, 16 GB stayed.
- Qwen3.6 35B was not run: there was no room for its 20 GB.

## After the third review (December 27, 2026)

A task now belongs to whoever promised its own verb ("I will send it", not "I will ask Marek to send it"), and a day gets its date only at the end of the row and behind the row's own verb (`NotesGrammar`). Same calls, same cached answers:

| | found, tuning (of 30) | found, final (of 34) | right dates, final (of 9) |
| --- | --- | --- | --- |
| Qwen 4B, before | 25 | 28 | 7 |
| Qwen 4B, after | 25 | 28 | 6 |
| Gemma 26B, before | 27 | 30 | 7 |
| Gemma 26B, after | 27 | 30 | 6 |

The date that is missing now is "by Thursday, on all servers": the day is not at the end. An invented one is gone ("by Friday, the eleventh" had become December 4). One row of the final calls ("Jonas, can we test that?") was looked at while fixing the rule.

On the 12 AMI test meetings the 26B wrote 12 sure tasks and now 9. By the transcript, two of the three were nobody's promise; the third ("make the final presentation") moved to Not sure. That set was looked at once for this ("I think I'm going to" was refused at first), so it is no longer untouched. The table above, marked by hand, is from before this change.

Two decisions in other words are joined when all lines of one are among the other's. In AMI ES2011b that settles one of two pairs; the other pair shares one line only and stays.

## The summary paragraph (December 29, 2026)

Six AMI test meetings (ES2004b, ES2004d, IS1009b, IS1009d, TS3003b, TS3003c), each written by the everyday model (Qwen3.5 4B, the way of 0.3) and by Gemma 26B, from the human transcript and from what Sotto heard (`--input heard`). 59 sentences drawn by chance, shuffled, and marked against the human transcript before looking up who wrote them. Marked by one reader, a language model that also worked on this code: not a second person, and the everyday model has a style of its own ("Key decisions included"), so it was not fully blind. The key was opened after the last mark.

Right: said, and it stands the way the sentence says. Half: one part of it is wrong or not settled. Wrong: the main point is.

| | right | half | wrong |
| --- | --- | --- | --- |
| everyday, human transcript | 5 of 15 | 7 | 3 |
| everyday, heard | 8 of 15 | 5 | 2 |
| 26B, human transcript | 10 of 14 | 4 | 0 |
| 26B, heard | 12 of 15 | 2 | 1 |
| **everyday, together** | **13 of 30** | 12 | 5 |
| **26B, together** | **22 of 29** | 6 | 1 |

- 22 of 29 against 13 of 30 is hardly chance (p about 0.02). Heard against the human transcript shows no loss, but 15 sentences each are too few to say there is none.
- Mistakes of the everyday model: an idea given as decided 9, made up 4 (mostly how the meeting "concluded"), beside the point 2, an earlier state 1, a wrong detail 1.
- Mistakes of the 26B: an earlier state that was overturned later 4, a wrong detail 3. Never an idea given as decided.

### The repair

The everyday model was asked "where it ended up". It answered with "Key decisions included ..." and "The meeting concluded with ...": ideas called decisions, and endings nobody had. Since 4.2 it is asked for what was talked about and worked out, and such a sentence is taken out when another one stays (`MeetingNotes.withoutEmptySummary`). Decisions have their own list. The checked way of the 26B still finds its candidates with the old question, so its numbers stand.

Tried on meetings not used above, 41 sentences marked the same way (three heard: ES2004c, IS1009a, TS3003a; six from the transcript: ES2011b, ES2011d, IS1008b, IS1008d, TS3004b, TS3004d):

| everyday model | right | half | wrong | sentences of that kind |
| --- | --- | --- | --- | --- |
| before | 13 of 21 | 7 | 1 | 10 of 27 written |
| after | 14 of 20 | 6 | 0 | 0 of 22 written |

- 14 of 20 against 13 of 21 says nothing by itself (p 0.7): these meetings had fewer such mistakes to begin with. The reason to do it is the kind of sentence: over both rounds 8 of 26 were right, against 18 of 25 of the everyday model's others (p about 0.005). The first round is where the pattern was found, so that difference flatters the repair a little.
- The lists did not suffer: on the nine meetings as many decisions, tasks and questions as before; on the ten made-up calls 57 of 64 things found (59 before) and 9 of 39 traps taken (9).
- Not repaired: an earlier state told as the last one, in both models.

### Tasks of the 26B held to the transcript

On 11 of the AMI test meetings the 26B wrote 9 sure tasks. `TodoFinder.backing` calls 5 of them certain, and all 5 are right by reading. The other 4 are a maybe now; at least one of them was right. Of 65 tasks of the everyday model on 12 meetings it calls none certain (`--bench todo --step notes`).

### The marks of the first round

| meeting | written by, from | mark | mistake | sentence |
| --- | --- | --- | --- | --- |
| ES2004b | everyday, transcript | half | idea as decision | Decisions were made to focus on the largest market segment first, adopt a curved or molded shape to reduce strain, and incorporate the corporate Videoplus branding. |
| ES2004b | everyday, transcript | half | made up | The meeting concluded with specific design tasks assigned and a request for Me to gather additional market research data. |
| ES2004d | everyday, transcript | wrong | made up | The meeting concluded with action items for Ivan, Paula, and Uma to finalize specifications, costs, and survey delegation. |
| ES2004d | everyday, transcript | wrong | idea as decision | Key decisions included replacing the kinetic battery with a standard battery, increasing the budget by 50% for overheads, and confirming the project is top secret. |
| IS1009b | everyday, transcript | right |  | The team finalized the product strategy for a TV remote controller, focusing on a 25 Euro impulse purchase price and a single-device focus on T_V_ control. |
| IS1009b | everyday, transcript | half | idea as decision | Key decisions included eliminating the "whole house" concept, teletext, and a simultaneous button beep feature, while confirming the inclusion of a child lock function. |
| IS1009d | everyday, transcript | half | idea as decision | Key decisions included consolidating volume controls, eliminating duplicate mute buttons, and allocating budget for the voice recognizer. |
| IS1009d | everyday, transcript | half | idea as decision | The team agreed to evaluate the product with consumer research groups and is ready to proceed with the marketing strategy. |
| IS1009d | everyday, transcript | half | wrong detail | The meeting reviewed the new remote control prototype, confirming its snail-shaped design, rubber casing, and integrated voice recognition system. |
| TS3003b | everyday, transcript | right |  | The team agreed to target elderly people (60+) with a simple, aesthetic design focused on functionality rather than high-tech internal materials. |
| TS3003b | everyday, transcript | half | beside the point | The meeting discussed adapting the air conditioning system in wings C and E and finalized the design strategy for a new remote control. |
| TS3003b | everyday, transcript | wrong | idea as decision | Key decisions included prioritizing a docking station over an LCD screen, localizing the product via a language button, and adapting the UI for cultural differences. |
| TS3003c | everyday, transcript | right |  | The session concluded with a plan to fill out questionnaires before the team begins collaborative design work. |
| TS3003c | everyday, transcript | right |  | Key decisions included selecting a basic battery over kinetic or solar energy, defining the target market as customers aged sixty to eighty, and establishing a single curved case shape. |
| TS3003c | everyday, transcript | right |  | The meeting covered the conceptual design of a remote control and docking station for elderly users, finalizing specifications and design choices. |
| ES2004b | everyday, heard | half | idea as decision | Key decisions included focusing on TV and video functions, adopting an ergonomic curved shape, and incorporating specific safety and usability features like alarms and rechargeable batteries. |
| ES2004b | everyday, heard | half | earlier state | The meeting reviewed the design and functionality of a universal infrared remote control, balancing user-friendly features with corporate image requirements. |
| ES2004b | everyday, heard | wrong | made up | The discussion concluded with a plan to refine the design for regional markets and prepare materials for the next meeting. |
| ES2004d | everyday, heard | half | beside the point | Decisions were made regarding the rating scale, cost adjustments, and budget considerations, with the project marked as top secret. |
| ES2004d | everyday, heard | wrong | made up | The meeting concluded with a celebration and the preparation of a meeting summary. |
| ES2004d | everyday, heard | right |  | The team finalized the design of a kinetic charger remote, settling on a clamshell shape with anti-RSI rubber buttons and removing the voice recognition feature from the standard product. |
| IS1009b | everyday, heard | half | idea as decision | Key decisions included targeting all TV users with optional subgroup features, designing a single remote shape with removable colored cases, and prioritizing safety and usability for elderly or nervous users. |
| IS1009b | everyday, heard | right |  | The discussion concluded with tasks assigned to investigate design variations and explore alternative solutions for user-specific needs. |
| IS1009d | everyday, heard | half | idea as decision | Key decisions included the product's battery-operated nature, interface layout, and international usability strategy, with the team rating the project's shape, color, and feel as excellent. |
| IS1009d | everyday, heard | right |  | The meeting reviewed the new remote control prototype, confirming speech recognition as the primary marketing feature alongside its snail shell design. |
| IS1009d | everyday, heard | right |  | The discussion concluded with the agreement that the product is ready to launch and the team celebrated the successful project completion. |
| TS3003b | everyday, heard | right |  | The group agreed to focus on a docking station for lost remotes and battery charging, while keeping teletext and subtitles as essential features. |
| TS3003b | everyday, heard | right |  | The meeting focused on defining project requirements for a new TV remote control, shifting the target market from 16-45 to real elderly people aged 60-80. |
| TS3003c | everyday, heard | right |  | The meeting covered the conceptual design of a remote control, focusing on component specs, design trends, and target demographics for users aged 60 to 80. |
| TS3003c | everyday, heard | right |  | Key decisions included adopting a single remote design with a wood-colored case finish and a docking station, while rejecting voice recognition and kinetic energy sources. |
| ES2004b | 26B, transcript | right |  | The product will focus on TV and video functions with a flip-open design and a single internal engineering design for different external bodies. |
| ES2004b | 26B, transcript | right |  | The design will be uncluttered and prioritize a user-friendly interface for a wide age range. |
| ES2004d | 26B, transcript | right |  | The prototype features a plastic body with changeable rubber casing and a kinetic charger. |
| ES2004d | 26B, transcript | half | wrong detail | The current design will proceed to prototype production and marketing using a seven-point scale for evaluation. |
| IS1009b | 26B, transcript | right |  | The target group is everyone with a television, with features for subgroups to be determined by budget. |
| IS1009b | 26B, transcript | right |  | The product will control the TV and use the corporate color and design. |
| IS1009b | 26B, transcript | right |  | The feasibility of different shapes, button functionality, and a single base model with cosmetic variations remains open. |
| IS1009d | 26B, transcript | right |  | The primary marketing selling points are the unique visual appearance and integrated voice recognition. |
| IS1009d | 26B, transcript | right |  | The design features a snail-shaped body with symbols on the buttons and a battery-powered energy source. |
| IS1009d | 26B, transcript | right |  | The cost of the voice recogniser within the current budget remains an open question. |
| TS3003b | 26B, transcript | half | earlier state | The target group remains open between elderly people and people aged forty to eighty, while the costs for teletext and an LCD screen are unknown. |
| TS3003b | 26B, transcript | right |  | The project focuses on a remote suitable only for TV to ensure simplicity and a faster time to market. |
| TS3003b | 26B, transcript | half | wrong detail | The design prioritizes functionality and ease of use over a high-end design. |
| TS3003c | 26B, transcript | half | wrong detail | The product features a single-curved case with a large LCD screen and a docking station for battery reloading. |
| ES2004b | 26B, heard | wrong | earlier state | A universal control handset with consistent internal engineering and a single number input function will be developed through several design prototypes. |
| ES2004b | 26B, heard | right |  | The design could feature a flip-open model, a smaller size, an anti-slip feature, a find-me function, or a touch screen panel. |
| ES2004d | 26B, heard | right |  | The product features a bright, funky, five by three clamshell design with a plastic body, rubberized outer casing, and an inset black and white touchscreen. |
| ES2004d | 26B, heard | right |  | The current prototype design will proceed for marketing. |
| IS1009b | 26B, heard | right |  | The design will maintain corporate image through specific colors and branding for a target group of everyone with a TV. |
| IS1009b | 26B, heard | right |  | The product could feature a 25 euro price point, tactile button shapes, or light-emitting features. |
| IS1009b | 26B, heard | right |  | The product will focus on controlling the TV to ensure a timely market release and maintain corporate image. |
| IS1009d | 26B, heard | right |  | The cost of the voice recognizer within the current budget and management presentation remains open. |
| IS1009d | 26B, heard | right |  | The device features a plastic case, a single chip on a printed circuit board, and buttons with numbers and symbols. |
| IS1009d | 26B, heard | right |  | The primary marketing selling points are the unique visual design and the integrated voice recognition feature. |
| TS3003b | 26B, heard | half | earlier state | The target market is people aged forty plus, though the group could be specifically defined as people aged sixty to eighty. |
| TS3003b | 26B, heard | right |  | The product includes a teletext function to assist with subtitles. |
| TS3003b | 26B, heard | half | earlier state | The team will prioritize between a docking station and an LCD screen due to budget constraints, or these could be included to provide extra functionality or ease of use. |
| TS3003c | 26B, heard | right |  | The product features a single-curved case with a top-mounted display and a docking station for a simple battery. |
| TS3003c | 26B, heard | right |  | The design includes a standard remote control with interchangeable wood-colored or plastic cases. |

### The marks of the second round

| meeting | version, from | mark | mistake | sentence |
| --- | --- | --- | --- | --- |
| ES2004c | before, heard | half | earlier state | Key decisions included excluding voice recognition from the primary design, adopting a flip design with fruit/vegetable themes, and selecting kinetic charging. |
| ES2004c | before, heard | half | made up | The session concluded with a plan to verify the financial feasibility of low-cost voice recognition features. |
| ES2004c | before, heard | right |  | The meeting discussed the conceptual design of a remote control, covering materials, user interface, and market trends. |
| IS1009a | before, heard | half | wrong detail | The group discussed user requirements, including a target selling price of €25, a production cost under €1,250, and a company profit goal of €50 million. |
| IS1009a | before, heard | right |  | Paula, the project manager, explained that the team will work individually on functional, conceptual, and detailed designs before discussing them in the next session. |
| IS1009a | before, heard | right |  | The meeting introduced the team members and outlined the project to design a new, trendy, and multifunctional television remote control. |
| TS3003a | before, heard | right |  | The discussion concluded with a brief brainstorming session on potential features like multi-device control and battery status displays. |
| TS3003a | before, heard | right |  | Paula, the project manager for Real Reaction, led a kickoff meeting to introduce the new remote control project, which aims to create a trendy, user-friendly device with a 25 euro selling price and a 50 million euro profit target. |
| TS3003a | before, heard | right |  | The team reviewed the project phases, including functional, conceptual, and detailed design, and completed a practical training session using the smartboard tools. |
| ES2011b | before, transcript | half | made up | The meeting concluded with tasks assigned to verify compatibility requirements and finalize the questionnaire. |
| ES2011b | before, transcript | half | wrong detail | Martin presented usability test results and finalized design decisions for a new remote control, focusing on the 19 to 35 age demographic. |
| ES2011d | before, transcript | right |  | The session concluded with a discussion on the scope of required deliverables, specifically regarding final reports. |
| ES2011d | before, transcript | right |  | The team finalized the product shape as a round, joystick-like form and agreed on the method for calculating average evaluation scores. |
| IS1008b | before, transcript | half | idea as decision | The session concluded with a decision to start with all proposed features and take a lunch break before resuming. |
| IS1008b | before, transcript | right |  | Key discussions included remote control usage, speech recognition strategies, and user interface design principles. |
| IS1008d | before, transcript | right |  | Key topics included microphone placement, vendor negotiations, sales channels, and production timelines. |
| IS1008d | before, transcript | right |  | The meeting reviewed the prototype presentation of a remote control with a flip panel, LCD screen, and customizable wood material, finalizing design decisions and launch strategies. |
| TS3004b | before, transcript | right |  | Key decisions included prioritizing simple, universal designs with unique colors or shapes over LCD screens and speech recognition. |
| TS3004b | before, transcript | half | earlier state | The team finalized technical specifications for the primary remote, including LED indicators and button layouts, while also outlining a separate design concept for a younger audience. |
| TS3004d | before, transcript | right |  | The team finalized the prototype design for a device targeting young people under forty, incorporating speech recognition, a slide-open mechanism, and a semi-transparent front with color-changing LEDs. |
| TS3004d | before, transcript | wrong | made up | The meeting concluded with Ivan assigned to finalize drawings and reports, and Me tasked with documenting the work. |
| ES2004c | after, heard | right |  | The team also agreed on an LCD screen with a GUI and a detachable body case. |
| ES2004c | after, heard | right |  | The meeting discussed the conceptual design of a remote control, settling on a flip design with a "spongy" feel and fruit/vegetable themes. |
| IS1009a | after, heard | right |  | The team introduced themselves and discussed the project plan for designing a new, trendy, and multifunctional television remote control. |
| IS1009a | after, heard | right |  | The group brainstormed user improvements, focusing on making the device compact, multifunctional for home appliances, and equipped with sensors to locate it in dark spots. |
| IS1009a | after, heard | half | wrong detail | They outlined three design phases (functional, conceptual, and detailed) and reviewed project constraints including a €25 selling price, €50 million company profit goal, and a production cost under €1250. |
| TS3003a | after, heard | right |  | The group discussed the project's financial goals, including a 25 euro selling price, 50 million euro profit aim, and a 12.50 euro production cost limit. |
| TS3003a | after, heard | right |  | They also brainstormed potential features like multi-device operation via infrared and a battery status display. |
| TS3003a | after, heard | right |  | Paula introduced the Real Reaction project for a new remote control, outlining the team roles, functional design phases, and the use of smartboards for training. |
| ES2011b | after, transcript | half | idea as decision | The target audience was defined as 19 to 35-year-olds, and the remote will feature a silver and yellow color scheme with a buzzer for location indication. |
| ES2011b | after, transcript | half | wrong detail | Martin presented usability test results indicating users primarily interact with channel selection, teletext, volume, and power buttons, leading to the removal of teletext from the design list. |
| ES2011d | after, transcript | right |  | The group agreed on a 1-7 scale evaluation method to assess technological innovation and ease of use, with Martin to present the evaluation table and slide deck. |
| ES2011d | after, transcript | right |  | The team discussed a remote control design featuring interchangeable vegetable/fruit bases and a central wheel, eventually deciding to replace the broccoli shape with a round, joystick-like form for better comfort. |
| IS1008b | after, transcript | half | made up | Action items were assigned to Ivan, Paula, Ed, and Christine to finalize designs, costs, and technical recommendations. |
| IS1008b | after, transcript | right |  | The meeting covered functional design, project management, and new project requirements, including remote control functions and corporate image. |
| IS1008d | after, transcript | right |  | Specific tasks were assigned to negotiate costs, present market analysis, and coordinate promotional campaigns. |
| IS1008d | after, transcript | right |  | The meeting reviewed the prototype presentation of a remote control with a flip panel, LCD screen, and customizable wood material, confirming the side microphone placement and inclusion of the LCD display. |
| TS3004b | after, transcript | half | earlier state | The meeting reviewed marketing findings on remote control usability, prioritizing simple design for the 40+ demographic while considering a separate flashy design for users under 40. |
| TS3004b | after, transcript | right |  | Technical details were outlined regarding infrared patterns, chip configuration, and energy sources, with specific attention to button placement and LED visibility. |
| TS3004d | after, transcript | right |  | The team agreed to include speech recognition, a speaker, and a home station in the prototype design, confirming the production cost is 12.3 Euros. |
| TS3004d | after, transcript | half | made up | Ivan was tasked with creating drawings and reports, while Me will take pictures of the work. |

## Not measured

Real calls, the kinds of meeting other than General, how much notes slow a dictation, and Catch Me Up on real talk.
