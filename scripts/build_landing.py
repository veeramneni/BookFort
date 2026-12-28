"""Render static BookFort resources. No browser-side content fetches."""
import json
from html import escape
from pathlib import Path

root = Path(__file__).resolve().parents[1]
out = root / "build/landing"
out.mkdir(parents=True, exist_ok=True)
base = "https://bookfort.app"
pages = {}
styles = ["watercolor", "clay", "papercut", "crayon", "comic", "inkwash"]


def add(slug, title, intro, body, related="", category="Explore BookFort"):
    pages[slug] = title, intro, body, related.split(), category


def sections(text):
    return "".join(f"<h2>{line.split('|')[0]}</h2><p>{line.split('|')[1]}</p>"
                   for line in text.strip().splitlines())


def screen(name, alt):
    return f'<img class="phone" src="/assets/screens/{name}.jpg" alt="{alt}" width="576" height="1024">'


add("storybook-maker-for-kids", "Storybook maker for kids",
    "Try a three-page book about a dragon who wants to bake a cake. A child can tell the story aloud while a grown-up helps with the first few words.",
    screen("03-characters", "Choosing the cast of a dragon story in BookFort") + sections("""
Give the hero a problem|In BookFort, start a book and invent a character. Try a tiny dragon with a very big sneeze. Give the dragon a reason to hurry. Who is coming to dinner?
Write one change per page|Page one might read “I promised Gran a cake.” On page two, the dragon sneezes and melts the bowl. Pause here. Let the child decide whether the final page needs a new bowl, a new recipe or a surprise guest.
Read it like an audience|Choose the characters in each scene and illustrate the pages with a parent’s permission. Play the narration. If a listener asks where Gran went, add a line or a picture that answers the question.
"""), "story-idea-generator first-book sample-stories")

add("ai-storybook-maker", "AI storybook maker for young illustrators",
    "Kids write the words. With a parent’s permission, BookFort uses AI to illustrate each scene. Compare three ways to picture the same little dragon.",
    '<div class="tiles">' + ''.join(f'<figure><img width="512" height="512" src="/assets/styles/{s}.jpg" alt="Pip in {s}"><figcaption>{s.title()}</figcaption></figure>' for s in styles[:3]) + '</div>' + sections("""
Start with a visible action|“Pip felt left out” tells us what Pip feels. “Pip sat outside the tent holding two mugs” gives the picture a job. Ask what a reader might guess from those mugs.
Direct the scene|Keep the same named character in the cast and select who appears on each page. Pick one of six art styles. Watercolor can soften a rainy walk, while comic art can make a splash feel enormous.
Review the picture together|Check small details like the number of mugs. Generated pictures can get things wrong. Leave identifying details out of prompts. Parents can manage AI permissions in Parent Studio and review the <a href="/privacy">privacy policy</a>.
"""), "make-your-own-picture-book bookfort-plus")

add("creative-writing-for-kids", "Creative writing for kids",
    "Turn one ordinary sentence into a scene with three quick edits. Try saying each version out loud before choosing one for the book.",
    sections("""
Trade a label for a sound|Start with “The kitchen was spooky.” Close your eyes and listen. Try “Something inside the bread bin tapped back.” Which version makes you want to hear the next line?
Let somebody disagree|Give two characters different ideas about that sound. “It’s the toaster,” said Jo. “Then why did it just ask for jam?” whispered Sam.
Leave a clue|Pick an object that could explain the tapping. Slip it into an earlier picture. Read the finished story twice and see who catches the clue the second time.
"""), "writing-prompts creative-writing-activities writing-prompt-generator")

add("make-your-own-picture-book", "Make your own picture book",
    "Plan four pictures before you write. Fold a sheet of paper twice, open it out and sketch one scene in each rectangle.",
    screen("04-editor", "BookFort page editor with a picture and scene characters") + sections("""
Draw the same place twice|In the first box, draw a quiet bus stop. In the second, add an enormous wet paw print. Keep the bench in the same spot so the new detail stands out.
Use the page turn|In box three, show only the tip of a tail. Save the fourth box for the surprise. What kind of creature takes the bus?
Pair pictures with words|Try “The driver checked his watch again.” The picture already shows the tail. The sentence adds the wait. Put each scene on a BookFort page, preview the sequence and export a PDF to print or share privately.
"""), "story-planning-worksheet story-title-generator ai-storybook-maker")

add("bedtime-story-maker", "Bedtime story maker for families",
    "Build a quiet read-aloud in five minutes. Let your child choose a sleepy animal, a familiar sound and a cozy place to land.",
    sections("""
Begin with a small errand|“Mouse had one last letter to deliver.” Choose a destination close to home. A mailbox under a mushroom is far enough for one evening.
Repeat a line|At each stop say “One little step, one little yawn.” Leave the last word for your listener. Swap a rustling leaf for a quieter sound on each page.
Come home|Reveal that the letter is a goodnight wish addressed to Mouse. End with the same sound you began with, now heard from bed. Save the story in BookFort to read again tomorrow.
"""), "bedtime-story-ideas sample-stories")

add("homeschool-writing-activities", "Homeschool writing activities",
    "Use one backyard observation for a three-day language arts project. Bring a pencil, paper and a question about something small.",
    sections("""
Day one · Observe|Watch a trail of ants for five minutes. Record three things you can see and one thing you wonder about. Keep observations and guesses in separate columns.
Day two · Change the narrator|Tell the trip from an ant’s viewpoint. A younger writer can dictate captions for three drawings. An older writer can give two ants different opinions about the quickest route.
Day three · Publish and reflect|Arrange the pages in BookFort or staple a paper booklet. Invite a listener to retell the route. Mark where they got lost and revise one sentence. Keep the first draft beside the final copy to compare.
"""), "creative-writing-activities story-planning-worksheet")

add("sample-stories", "Short stories to read together",
    "Read an illustrated adventure with Pip, then try two original mini stories. Pause before each ending and invite a different one.",
    '<h2>Pip and the Lost Star</h2>' + ''.join(f'<figure><img width="720" height="720" src="/assets/{file}.jpg" alt="{alt}"><figcaption>{caption}</figcaption></figure>' for file, alt, caption in [
        ("pips-cave", "Pip hiding under a quilt", "Every night Pip hid under his blanket. Then one evening Biscuit came knocking. “A star fell into the woods. It’s even more afraid of the dark than you are!”"),
        ("star-in-the-woods", "Ollie, Pip and Biscuit beside a glowing star", "Pip took his blanket along. Captain Ollie had spotted the trembling star in a tree. Pip wrapped it up. Together they counted to three."),
        ("star-in-the-sky", "The friends looking up at the night sky", "Pip spread his wings and flew the star home. That night he left a corner of his blanket turned down so the starlight could get in.")]) + sections("""
The loudest library|Every time Kit opened a book, a noise escaped. A roar. A whistle. A waterfall. The librarian handed Kit a very thin book. “What’s in this one?” Kit whispered. A tiny voice whispered back, “You.”
A pocket full of Tuesday|On Wednesday, Rue found a spare Tuesday in her coat. She could spend it doing anything. She went back to the park and sat beside the boy who had eaten lunch alone. On Thursday he saved her a seat.
""") + screen("01-story-page", "Reading an illustrated story in the app"), "bedtime-story-maker story-dice")

add("bookfort-plus", "BookFort Plus and Free compared",
    "Both plans let families create characters, write books and read together. Plus adds room for longer stories and more AI illustrations.",
    sections("""
Free · 100 illustrations a month|Write up to 16 main story pages per book. A four-scene picture book or a week of illustrated journal entries fits comfortably within that page limit.
Plus · 200 illustrations a month|Write up to 32 main story pages per book. If you plan a 20-page adventure, Plus lets you keep it in one volume. The illustration allowance is monthly, separate from the page limit.
Buying and managing Plus|Check Parent Studio → Settings for current limits, local price and billing period. Plus renews automatically. Manage cancellation through the store that billed you, even if you delete the app. See <a href="/terms#subscriptions">subscription terms and restore instructions</a>.
"""), "storybook-maker-for-kids ai-storybook-maker")

ideas = """a snail who delivers thunder|a lost cloud|a fox with a spare shadow|a moon gardener|a tiny whale|a retired wizard|a shy drummer|a robot beekeeper|a dragon baker|a singing suitcase""".split("|")
events = """finds a door in a puddle|gets a letter from tomorrow|borrows the last color|has to teach a mountain to whisper|discovers a town inside a shoe|hears a song under the floor|swaps places with a statue|finds a map on a pancake|must return a borrowed rainbow|loses the word for hello""".split("|")
places = "a lighthouse|a floating school|a clock tower|a midnight market|a coral castle|a snowy orchard".split("|")
names = "Pip|Fern|Milo|Kit|Nell|Zuzu|Tavi|Bram|Poppy|Otis|Lumi|Juno".split("|")
surnames = "Bramblebell|Puddlefoot|Cloudskip|Mossbutton|Frostfin|Quill|Pebblewick|Tumbletoast|Starling|Copperleaf".split("|")
tools = [
    ("story-idea-generator", "Story idea generator", "Mix a hero and a problem. Decide what the hero tries first, then give the plan one funny flaw.", "New idea", [ideas, events], "{0} {1}. What happens next?"),
    ("character-name-generator", "Character name generator", "Find a name for an imaginary hero. Say it in a whisper and a shout. Which version suits the character?", "New name", [names, surnames], "{0} {1}"),
    ("writing-prompt-generator", "Creative writing prompt generator", "Try a timed writing challenge. Spend three minutes writing, then underline one sentence to keep.", "New prompt", [["Write a diary entry", "Tell a mystery", "Write a postcard", "Start a conversation", "Write a news report", "Describe a dream"], places, ["without using the word “I”", "using three sounds", "with a secret message", "ending with a question", "from a bird’s point of view"]], "{0} set in {1}, {2}."),
    ("story-title-generator", "Story title generator", "Try a title before you start writing. When you finish, check whether the title gives away the ending.", "New title", [["The Last", "My Invisible", "The Upside-Down", "The Sleepy", "The Secret", "The Runaway"], ["Castle", "Teapot", "Train", "Kite", "Door", "Elephant", "Island"], ["Beyond the Moon", "Under My Bed", "at Number Nine", "in the Fog", "of Button Bay", "That Came to Tea"]], "{0} {1} {2}"),
    ("story-dice", "Story dice", "Roll three six-sided dice for a character, place and surprise. Take turns adding a sentence. Roll again to start a new chapter.", "Roll dice", [ideas[:6], places, events[:6]], "{0} · {1} · {2}")]
for slug, title, intro, label, pools, pattern in tools:
    config = escape(json.dumps([pools, pattern]))
    add(slug, title, intro, f'''<div class="play" data-roll="{config}">
    <output aria-live="polite">{pattern.format(*(p[0] for p in pools)).capitalize() if slug == 'story-idea-generator' else pattern.format(*(p[0] for p in pools))}</output>
    <button type="button">{label}</button></div><script defer src="/assets/roll.js"></script>
    <p>Free to use. No sign-in or typing needed. Each draw happens in this browser.</p>
    <h2>Keep your favorite</h2><p>Write it down before drawing again. Use the <a href="/story-planning-worksheet">printable planner</a> to turn it into a beginning, a surprise and an ending.</p>''', "writing-prompts first-book", "Free tools")

add("story-planning-worksheet", "Printable story planning worksheet",
    "Print a blank planner or fill it in here first. Use fictional names. Your draft stays on this page and clears when you reload.",
    '<div class="sheet">' + ''.join(f'<label>{q}<textarea maxlength="180" autocomplete="off" spellcheck="false"></textarea><span></span></label>' for q in ["Working title", "Who wants what?", "Where does it happen?", "What goes wrong?", "What does the hero try?", "How does it end?"]) + '</div><button id="print">Print or save as PDF</button><script defer src="/assets/roll.js"></script>', "character-name-generator story-title-generator", "Free tools")

def guide(slug, title, intro, body, links):
    add(slug, title, intro, body, links, "Writing guides")


def numbered(lines):
    return "<ol>" + "".join(f"<li>{line}</li>" for line in lines) + "</ol>"


guide("writing-prompts", "50 creative writing prompts for kids",
      "Pick a number from 1 to 50. Read the opening aloud, then write what happens a minute later. Try a different ending with a friend.",
      numbered([f"{hero.capitalize()} {event}. {question}" for i, hero in enumerate(ideas)
                for j, question in enumerate(["Who notices first?", "What could go wrong?", "What secret does a friend know?", "What changes by sunset?", "What would you do to help?"])
                for event in [events[(i+j) % len(events)]]]), "writing-prompt-generator story-dice")

guide("bedtime-story-ideas", "25 bedtime story ideas",
      "Choose a story by the sound you want to end on. Repeat the sound softly whenever the hero gets one step closer to bed.",
      "".join(f"<h2>{sound}</h2>"+numbered(lines.split("|")) for sound, lines in [
          ("Rain", "A frog counts drops on a lily pad.|A cloud tucks the garden in.|A mouse shelters under a spoon.|Two boots wait for morning.|A snail draws a silver path home."),
          ("Waves", "A shell remembers a lullaby.|A seal finds a pillow of foam.|A lighthouse blinks goodnight.|A boat rocks a sleepy gull.|A whale sings the tide out."),
          ("Leaves", "A squirrel packs one last acorn.|A maple folds up its shade.|A fox follows a falling leaf.|A moth delivers a tiny quilt.|A hedgehog makes a rustling bed."),
          ("Humming", "A bee hums a flower closed.|A little train parks beside its parent.|A kettle practices a quiet song.|A robot turns down its motor.|A moon buggy coasts into its garage."),
          ("Breathing", "A bear teaches a cub to sigh.|A balloon settles on a shelf.|A kitten naps beside a book.|A dragon blows a warm breeze.|A giant falls asleep beside a hill.")]), "bedtime-story-maker sample-stories")

guide("first-book", "How to help your child write a first book",
      "Start with a story your child already tells at dinner. Ask permission to write down their words exactly, including the funny parts.",
      sections("""
Listen for the turning point|Ask “When did things change?” If the story is about losing a mitten, the turning point might be spotting something red in a bird’s nest. Put that moment on its own page.
Make a paper draft|Give each moment a sticky note. Move the notes until a listener can follow along. Ask your child to draw whatever the words leave out.
Edit one thing together|Read back the story in a flat voice. Where does your child interrupt to correct you? Add that detail. Let them pick a title and decide who gets the first reading.
"""), "story-planning-worksheet storybook-maker-for-kids")

guide("create-a-story-character", "How to create a story character",
      "A name and a drawing give a hero a face. A choice gives them a story. Try interviewing a character before writing page one.",
      sections("""
Ask what they carry|Fern always carries a spare pair of socks. Why? Perhaps she runs a ferry for mice. Choose a different object and see how quickly her job changes.
Ask what they avoid|Fern hates wet feet. Now give her a passenger who needs a ride across a flooded kitchen. Ask what she might try before stepping in.
Ask what they give away|Fern turns her spare socks into a pair of boats. Draw her pockets before and after the rescue. A missing object can show how a character has changed.
"""), "character-name-generator creative-writing-for-kids")

guide("creative-writing-activities", "10 creative writing activities for elementary students",
      "Choose one ten-minute activity. Partners can trade roles halfway through, with one child telling and the other sketching.",
      numbered(["Draw a map and write directions to a hidden snack.", "Describe a mystery object without naming it. Swap and guess.", "Write a letter of complaint from a squeaky chair.", "Retell recess from the point of view of a ball.", "Write a scene using only two voices and no narrator.", "Invent a weather forecast for a town made of paper.", "Trade opening lines and finish each other’s stories.", "Write three captions for one drawing, each with a different mood.", "Make a missing poster for the color blue.", "Take a hundred-word story and cut it to fifty. Read both versions aloud."]), "homeschool-writing-activities story-dice")

guide("imagination-to-picture-book", "Turn a child’s imaginary world into a picture book",
      "When a child invents a whole world, choosing one small corner makes it easier to finish a book. Start with a place they can draw.",
      sections("""
Choose one rule|In a city of floating houses, everyone ties their front door to a tree. Draw the street on an ordinary day. What happens when someone forgets the knot?
Follow one pair of eyes|Tell the story through the mail carrier’s eyes. Show the empty tree, a trail of envelopes and a rooftop just above the clouds. Let the pictures reveal the chase.
Return to the opening picture|Draw the street again with one change. Maybe every house now has an anchor. Ask a reader what happened between the two pictures before adding the final caption.
"""), "make-your-own-picture-book create-a-story-character")


def cards(slugs):
    return '<div class="cards">' + ''.join(
        f'<a href="/{slug}">{pages[slug][0]} <span aria-hidden="true">→</span></a>'
        for slug in slugs) + '</div>'


for slug, title, intro, groups in [
        ("tools", "Free storytelling tools for kids", "Pick a starting point or print a plan for your next story.", ["Free tools"]),
        ("resources", "Writing resources for families", "Try an activity together, read a short story or explore the BookFort app.", ["Free tools", "Writing guides", "Explore BookFort"])]:
    add(slug, title, intro, "".join(f"<h2>{g}</h2>" + cards([k for k,v in pages.items() if v[4] == g]) for g in groups), category="BookFort")

for i, (slug, (title, intro, body, related, category)) in enumerate(pages.items()):
    url = base + "/" + slug
    desc = escape(intro)
    schema = {"@context": "https://schema.org", "@type": "Article" if category == "Writing guides" else "WebPage",
              "name": title, "headline": title, "description": intro, "url": url,
              "publisher": {"@type": "Organization", "name": "Googly, LLC", "url": base + "/"}}
    more = '<h2>Try next</h2>' + cards(related) if related else ''
    (out / slug).write_text(f'''<!doctype html>
<html lang="en"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title} | BookFort</title><meta name="description" content="{desc}">
<link rel="canonical" href="{url}"><link rel="icon" href="/assets/bookfort-icon.png">
<meta property="og:title" content="{title} | BookFort"><meta property="og:description" content="{desc}">
<meta property="og:type" content="website"><meta property="og:url" content="{url}">
<meta property="og:image" content="{base}/assets/bookfort-share.jpg"><meta name="twitter:card" content="summary_large_image">
<link rel="stylesheet" href="/styles.css"><link rel="stylesheet" href="/assets/resources.css">
<script type="application/ld+json">{json.dumps(schema)}</script></head>
<body><a class="skip" href="#main">Skip to content</a>
<header class="wrap masthead"><a class="wordmark" href="/"><img src="/assets/bookfort-icon.png" width="44" height="44" alt="">BookFort</a>
<nav><a href="/tools">Free tools</a><a href="/resources">Resources</a><a class="nav-cta" href="/#download">Get the app</a></nav></header>
<main id="main" class="wrap guide"><div class="head"><img src="/assets/styles/{styles[i%6]}.jpg" width="512" height="512" alt="">
<p class="eyebrow">{category}</p><h1>{title}</h1><p>{intro}</p></div>
<article>{body}</article><aside>{more}<p><a href="/#download">Make your storybook with BookFort →</a></p></aside></main>
<footer class="wrap footer"><a class="wordmark" href="/">BookFort</a><nav><a href="/bookfort-plus">Plans</a><a href="/privacy">Privacy</a><a href="/terms">Terms</a></nav></footer>
</body></html>''')

urls = ["", "privacy", "terms", *pages]
(root / "landing/sitemap.xml").write_text('<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n' +
    ''.join(f'  <url><loc>{base}/{s}</loc></url>\n' for s in urls) + '</urlset>\n')
