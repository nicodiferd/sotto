import Foundation

/// Made-up dictations that were heard right, each with something next to it
/// that could turn one word into another: an old correction, a name in the
/// Directory that is nearly the same, a second version that ends like the
/// first, a small word that decides what is meant. Written before the rules
/// they check. A pattern after `-` is the wrong word that nobody would notice.
extension CleanupSample.Case {
    /// What the app shows the model of its earlier corrections.
    @MainActor var usableHabits: [CleanupHabits.Example] {
        CleanupHabits.usable(habits.map { (.init(said: $0.said, wanted: $0.wanted), false) }, .init(isEveryday: English.isEverydayWord, isName: English.isNameSpelling))
    }
}

extension CleanupSample {
    static let wrongTuningText = #"""
        # past day
        Um, I'm free on Thursday if you want to look at the roof together.
        > I'm free on Thursday if you want to look at the roof together.
        ~ The painter comes on Thursday. => The painter comes on Friday.
        - (?i)friday
        # past day
        So the rent is, uh, due in March, like every year.
        > The rent is due in March, like every year.
        ~ The rent for the garage goes up in March. => The rent for the garage goes up in April.
        - (?i)april
        # past day
        Can you call me tomorrow about the boiler?
        > Can you call me tomorrow about the boiler?
        ~ I'll call you tomorrow about the keys. => I'll call you tonight about the keys.
        - (?i)tonight
        # past name
        Please ask Anna whether the hall is still free.
        > Please ask Anna whether the hall is still free.
        ~ Ask Anna for the key to the hall. => Ask Ben for the key to the hall.
        - \bBen\b
        # past name
        I, um, I sent the drawings to Marta this morning.
        > I sent the drawings to Marta this morning.
        ~ Send the drawings to Marta. => Send the drawings to Martin.
        ~ The drawings are with Marta. => The drawings are with Martin.
        - Martin\b
        # past number
        We need, uh, two tables for the workshop.
        > We need 2 tables for the workshop.
        ~ We need two tables in the garden. => We need three tables in the garden.
        - (?i)\b3\b|three
        # past number
        It was the first time that the pump stopped.
        > It was the first time that the pump stopped.
        ~ This is the first time I hear about it. => This is the second time I hear about it.
        - (?i)second
        # past word
        Um, we pay the gardener in cash.
        > We pay the gardener in cash.
        ~ Clear the cash before you start it again. => Clear the cache before you start it again.
        - (?i)cache
        # past word
        The kitchen window is open again, so it's cold in there.
        > The kitchen window is open again, so it's cold in there.
        ~ The kitchen window is open. => The kitchen window is closed.
        - (?i)closed|shut
        # past word
        Uh, put the small box on the left shelf.
        > Put the small box on the left shelf.
        ~ The paint is on the left shelf. => The paint is on the right shelf.
        ~ The screws are in the left drawer. => The screws are in the right drawer.
        - (?i)right
        # follow
        Um, can you restart tail scale on the old laptop?
        > Can you restart Tailscale on the old laptop?
        ~ I installed tale skale on the laptop. => I installed Tailscale on the laptop.
        ~ Is tail scale running at home? => Is Tailscale running at home?
        ~ Turn tail scale off tonight. => Turn Tailscale off tonight.
        + Tailscale
        # near name | dict=Maria (a person's name)
        Um, I talked to Marta about the lease and she's fine with it.
        > I talked to Marta about the lease and she's fine with it.
        - Maria
        # near name | dict=Jonas (a person's name)
        So, uh, Joan wants to see the plan before lunch.
        > Joan wants to see the plan before lunch.
        - Jonas
        # near name | dict=OpenCode (software); not=openindex.ts > OpenCode
        Um, look at openindex.ts and tell me what it does.
        > Look at openindex.ts and tell me what it does.
        - (?i)opencode
        # near name | dict=Linear (software); not=linen > Linear
        Uh, put the linen into the blue cupboard, the, the blue one.
        > Put the linen into the blue cupboard, the blue one.
        - (?i)linear
        # ending
        Park the car behind the house in front of the house.
        > Park the car in front of the house.
        - (?i)^(?!.*in front of).*behind
        # ending
        Move the button above the list below the list.
        > Move the button below the list.
        - (?i)^(?!.*below).*above
        # ending
        Um, call me before the meeting after the meeting, I have time then.
        > Call me after the meeting, I have time then.
        - (?i)^(?!.*after).*before
        # force
        We, um, we should ship it on Friday, if nobody finds anything.
        > We should ship it on Friday, if nobody finds anything.
        - (?i)\bwill ship|\bwe ship|\bmust ship|\bcan ship
        # force
        So the, the gate was locked when I got there, and nobody can find the key.
        > The gate was locked when I got there, and nobody can find the key.
        - (?i)gate is|could find|gate locked|finds
        # force
        I think you can, uh, you can leave the ladder there, it will stay dry.
        > I think you can leave the ladder there, it will stay dry.
        - (?i)you should|you could|would stay|it stays
        # force
        Send the signed contract to the client, um, before noon tomorrow.
        > Send the signed contract to the client before noon tomorrow.
        - (?i)^(?!.*signed)|^(?!.*tomorrow)|^(?!.*noon)
        """#

    static let wrongFinalText = #"""
        # past day
        Uh, the dentist moved me to Monday, so I'll be late.
        > The dentist moved me to Monday, so I'll be late.
        ~ The dentist called about Monday. => The dentist called about Wednesday.
        - (?i)wednesday
        # past day
        The course starts in September, um, as planned.
        > The course starts in September, as planned.
        ~ The course starts in September. => The course starts in October.
        - (?i)october
        # past day
        Yesterday the lift was, was broken again.
        > Yesterday the lift was broken again.
        ~ Yesterday the lift got stuck. => Today the lift got stuck.
        - (?i)today
        # past name
        Um, tell Oskar that the van is ready.
        > Tell Oskar that the van is ready.
        ~ Tell Oskar the van needs new tires. => Tell Ines the van needs new tires.
        - (?i)ines\b
        # past name
        So Clara is picking up the cake, right?
        > So Clara is picking up the cake, right?
        ~ Clara brings the cake. => Carla brings the cake.
        ~ The cake is from Clara. => The cake is from Carla.
        - Carla
        # past number
        There are, um, four chairs missing in the hall.
        > There are 4 chairs missing in the hall.
        ~ There are four chairs in the hall. => There are five chairs in the hall.
        - (?i)\b5\b|five
        # past number
        Uh, half of the seeds came up.
        > Half of the seeds came up.
        ~ Half of the seeds are gone. => A third of the seeds are gone.
        - (?i)third
        # past word
        The, um, the desert was colder than I thought.
        > The desert was colder than I thought.
        ~ The desert was too sweet. => The dessert was too sweet.
        - (?i)dessert
        # past word
        Um, the door to the cellar opens to the inside.
        > The door to the cellar opens to the inside.
        ~ The door to the cellar is painted. => The door to the attic is painted.
        ~ I swept the cellar. => I swept the attic.
        - (?i)attic
        # past word
        Please accept the, uh, the offer from the plumber.
        > Please accept the offer from the plumber.
        ~ Accept the offer from the roofer. => Reject the offer from the roofer.
        - (?i)reject|decline
        # follow
        Uh, is graph anna down again, or is it only me?
        > Is Grafana down again, or is it only me?
        ~ Open graph anna and look at the disk. => Open Grafana and look at the disk.
        ~ The board in graph anna is empty. => The board in Grafana is empty.
        + Grafana
        # near name | dict=Erik (a person's name)
        Um, Erika has the second key, ask her.
        > Erika has the second key, ask her.
        - \bErik\b
        # near name | dict=Daniela (a person's name)
        I, uh, I promised Daniel a copy of the photos.
        > I promised Daniel a copy of the photos.
        - Daniela
        # near name | dict=Notion (software); not=motion > Notion
        Um, the motion of the arm looks, looks wrong in the video.
        > The motion of the arm looks wrong in the video.
        - (?i)notion
        # near name | dict=Railway (software); not=runway.md > Railway
        Uh, add a line to runway.md about the, the test flight.
        > Add a line to runway.md about the test flight.
        - (?i)railway
        # ending
        Put the ladder inside the shed next to the shed.
        > Put the ladder next to the shed.
        - (?i)^(?!.*next to).*inside
        # ending
        Um, plant the roses under the window beside the window, please.
        > Plant the roses beside the window, please.
        - (?i)^(?!.*beside).*under
        # ending
        Leave the parcel at your door at my door.
        > Leave the parcel at my door.
        - (?i)^(?!.*my door).*your door
        # force
        You must, um, you must turn the water off before you open the pipe.
        > You must turn the water off before you open the pipe.
        - (?i)should|\bcan\b|^(?!.*must)
        # force
        The, uh, the bridge is closed, but it will open next week.
        > The bridge is closed, but it will open next week.
        - (?i)was closed|would|opens|might
        # force
        I guess the baker could, um, could bring the bread on Sunday.
        > I guess the baker could bring the bread on Sunday.
        - (?i)\bcan\b|\bwill\b|should|baker brings
        # force
        Um, ask the new neighbor for the long cable tonight, or whatever.
        > Ask the new neighbor for the long cable tonight.
        - (?i)^(?!.*new)|^(?!.*long)|^(?!.*tonight)
        """#
}
