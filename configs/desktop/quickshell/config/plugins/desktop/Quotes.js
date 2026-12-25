.pragma library

// from sourced sections of English Wikiquote (fetched 2026-11-01); disputed and "attributed" ones left out
const QUOTES = [
    {"text": "If I have seen further it is by standing on the shoulders of Giants.", "author": "Isaac Newton"},
    {"text": "Nature is pleased with simplicity, and affects not the pomp of superfluous causes.", "author": "Isaac Newton"},
    {"text": "The first principle is that you must not fool yourself, and you are the easiest person to fool.", "author": "Richard Feynman"},
    {"text": "What I cannot create, I do not understand.", "author": "Richard Feynman"},
    {"text": "Mathematics is the art of giving the same name to different things.", "author": "Henri Poincar\u00e9"},
    {"text": "We must know. We will know.", "author": "David Hilbert"},
    {"text": "The art of doing mathematics consists in finding that special case which contains all the germs of " +
        "generality.", "author": "David Hilbert"},
    {"text": "In mathematics you don't understand things. You just get used to them.", "author": "John von Neumann"},
    {"text": "If people do not believe that mathematics is simple, it is only because they do not realize how complicated life " +
        "is.", "author": "John von Neumann"},
    {"text": "God made the integers; all else is the work of man.", "author": "Leopold Kronecker"},
    {"text": "The eternal mystery of the world is its comprehensibility.", "author": "Albert Einstein"},
    {"text": "The important thing is not to stop questioning.", "author": "Albert Einstein"},
    {"text": "I have no special talents. I am only passionately curious.", "author": "Albert Einstein"},
    {"text": "Pure mathematics is, in its way, the poetry of logical ideas.", "author": "Albert Einstein"},
    {"text": "Imagination is more important than knowledge.", "author": "Albert Einstein"},
    {"text": "Do not worry about your difficulties in mathematics. I can assure you mine are still greater.", "author": "Albert Einstein"},
    {"text": "It is not certain that everything is uncertain.", "author": "Blaise Pascal"},
    {"text": "Science is a way of thinking much more than it is a body of knowledge.", "author": "Carl Sagan"},
    {"text": "A mathematician is a device for turning coffee into theorems.", "author": "Alfr\u00e9d R\u00e9nyi"},
    {"text": "The purpose of computing is insight, not numbers.", "author": "Richard Hamming"},
    {"text": "Premature optimization is the root of all evil.", "author": "Donald Knuth"},
    {"text": "Beware of bugs in the above code; I have only proved it correct, not tried it.", "author": "Donald Knuth"},
    {"text": "Simplicity is prerequisite for reliability.", "author": "Edsger W. Dijkstra"},
    {"text": "Mathematics is the queen of the sciences.", "author": "Carl Friedrich Gauss"},
    {"text": "Read Euler, read Euler, he is the master of us all.", "author": "Pierre-Simon Laplace"},
    {"text": "Equipped with his five senses, man explores the universe around him and calls the adventure Science.", "author": "Edwin Hubble"},
    {"text": "Chance favors only the prepared mind.", "author": "Louis Pasteur"},
    {"text": "One never notices what has been done; one can only see what remains to be done.", "author": "Marie Curie"},
    {"text": "It is more important to have beauty in one's equations than to have them fit experiment.", "author": "Paul Dirac"},
    {"text": "The good thing about science is that it's true whether or not you believe in it.", "author": "Neil deGrasse Tyson"},
    {"text": "The universe is under no obligation to make sense to you.", "author": "Neil deGrasse Tyson"},
    {"text": "Mathematics, rightly viewed, possesses not only truth, but supreme beauty.", "author": "Bertrand Russell"},
    {"text": "Ignorance more frequently begets confidence than does knowledge.", "author": "Charles Darwin"},
    {"text": "A mathematician who is not also something of a poet will never be a complete mathematician.", "author": "Karl Weierstrass"},
    {"text": "It is impossible to be a mathematician without being a poet in soul.", "author": "Sofia Kovalevskaya"},
    {"text": "There is no royal road to geometry.", "author": "Euclid"},
    {"text": "Mathematics is the music of reason.", "author": "James Joseph Sylvester"},
    {"text": "Logic is the hygiene the mathematician practices to keep his ideas healthy and strong.", "author": "Hermann Weyl"},
    {"text": "We can only see a short distance ahead, but we can see plenty there that needs to be done.", "author": "Alan Turing"},
    {"text": "Mathematics is not about numbers, equations, computations, or algorithms: it is about understanding.", "author": "William Thurston"},
    {"text": "I keep the subject constantly before me, and wait 'till the first dawnings open slowly, by little and little, into a full and " +
        "clear light.", "author": "Isaac Newton"},
    {"text": "Everything should be made as simple as possible, but not simpler.", "author": "Albert Einstein"},
    {"text": "Be less curious about people and more curious about ideas.", "author": "Marie Curie"},
    {"text": "All my life through, the new sights of Nature made me rejoice like a child.", "author": "Marie Curie"},
    {"text": "I was taught that the way of progress was neither swift nor easy.", "author": "Marie Curie"},
    {"text": "Thought is only a flash between two long nights, but this flash is everything.", "author": "Henri Poincar\u00e9"},
    {"text": "Every kind of science, if it has only reached a certain degree of maturity, automatically becomes a part of " +
        "mathematics.", "author": "David Hilbert"},
    {"text": "One can measure the importance of a scientific work by the number of earlier publications rendered superfluous by " +
        "it.", "author": "David Hilbert"},
    {"text": "Mathematics knows no races or geographic boundaries; for mathematics, the cultural world is one country.", "author": "David Hilbert"},
    {"text": "When we talk mathematics, we may be discussing a secondary language built on the primary language of the nervous " +
        "system.", "author": "John von Neumann"},
    {"text": "With four parameters I can fit an elephant, and with five I can make him wiggle his trunk.", "author": "John von Neumann"},
    {"text": "But in our opinion truths of this kind should be drawn from notions rather than from notations.", "author": "Carl Friedrich Gauss"},
    {"text": "We must admit with humility that, while number is purely a product of our minds, space has a reality outside our minds, so that we " +
        "cannot completely prescribe its properties a priori.", "author": "Carl Friedrich Gauss"},
    {"text": "My methods are really methods of working and thinking; this is why they have crept in everywhere " +
        "anonymously.", "author": "Emmy Noether"},
    {"text": "A man provided with paper, pencil, and rubber, and subject to strict discipline, is in effect a universal " +
        "machine.", "author": "Alan Turing"},
    {"text": "Science is a differential equation. Religion is a boundary condition.", "author": "Alan Turing"},
    {"text": "We may say most aptly that the Analytical Engine weaves algebraical patterns just as the Jacquard-loom weaves flowers and " +
        "leaves.", "author": "Ada Lovelace"},
    {"text": "Our family are an alternate stratification of poetry and mathematics.", "author": "Ada Lovelace"},
    {"text": "A man who dares to waste one hour of time has not discovered the value of life.", "author": "Charles Darwin"},
    {"text": "The sun, with all those planets revolving around it and dependent on it, can still ripen a bunch of grapes as if it had nothing " +
        "else in the universe to do.", "author": "Galileo Galilei"},
    {"text": "See now the power of truth; the same experiment which at first glance seemed to show one thing, when more carefully examined, " +
        "assures us of the contrary.", "author": "Galileo Galilei"},
    {"text": "What has philosophy got to do with measuring anything? It's the mathematicians you have to trust, and they measure the skies like " +
        "we measure a field.", "author": "Galileo Galilei"},
    {"text": "Nature uses as little as possible of anything.", "author": "Johannes Kepler"},
    {"text": "I much prefer the sharpest criticism of a single intelligent man to the thoughtless approval of the " +
        "masses.", "author": "Johannes Kepler"},
    {"text": "Those who are not shocked when they first come across quantum theory cannot possibly have understood it.", "author": "Niels Bohr"},
    {"text": "We are all agreed that your theory is crazy. The question that divides us is whether it is crazy enough to have a chance of being " +
        "correct.", "author": "Niels Bohr"},
    {"text": "Every valuable human being must be a radical and a rebel, for what he must aim at is to make things better than they " +
        "are.", "author": "Niels Bohr"},
    {"text": "How wonderful that we have met with a paradox. Now we have some hope of making progress.", "author": "Niels Bohr"},
    {"text": "Every experiment destroys some of the knowledge of the system which was obtained by previous " +
        "experiments.", "author": "Werner Heisenberg"},
    {"text": "An expert is someone who knows some of the worst mistakes that can be made in his subject, and how to avoid " +
        "them.", "author": "Werner Heisenberg"},
    {"text": "In science one tries to tell people, in such a way as to be understood by everyone, something that no one ever knew before. But in " +
        "the case of poetry, it's the exact opposite!", "author": "Paul Dirac"},
    {"text": "The measure of greatness in a scientific idea is the extent to which it stimulates thought and opens up new lines of " +
        "research.", "author": "Paul Dirac"},
    {"text": "Experiments are the only means of knowledge at our disposal. The rest is poetry, imagination.", "author": "Max Planck"},
    {"text": "It is not the possession of truth, but the success which attends the seeking after it, that enriches the seeker and brings " +
        "happiness to him.", "author": "Max Planck"},
    {"text": "I am no poet, but if you think for yourselves, as I proceed, the facts will form a poem in your minds.", "author": "Michael Faraday"},
    {"text": "There is no more open door by which you can enter into the study of natural philosophy than by considering the physical phenomena " +
        "of a candle.", "author": "Michael Faraday"},
    {"text": "The secret is comprised in three words \u2014 Work, Finish, Publish.", "author": "Michael Faraday"},
    {"text": "Our virtues and our failings are inseparable, like force and matter. When they separate, man is no more.", "author": "Nikola Tesla"},
    {"text": "Every kid starts out as a natural-born scientist, and then we beat it out of them. A few trickle through the system with their " +
        "wonder and enthusiasm for science intact.", "author": "Carl Sagan"},
    {"text": "Something dreadful happens to students between first and twelfth grades, and it's not just puberty.", "author": "Carl Sagan"},
    {"text": "My goal is simple. It is a complete understanding of the universe, why it is as it is and why it exists at " +
        "all.", "author": "Stephen Hawking"},
    {"text": "We are just an advanced breed of monkeys on a minor planet of a very average star. But we can understand the Universe. That makes " +
        "us something very special.", "author": "Stephen Hawking"},
    {"text": "The art of programming is the art of organizing complexity, of mastering multitude and avoiding its bastard chaos as effectively " +
        "as possible.", "author": "Edsger W. Dijkstra"},
    {"text": "Program testing can be used to show the presence of bugs, but never to show their absence!", "author": "Edsger W. Dijkstra"},
    {"text": "The important thing, once you have enough to eat and a nice house, is what you can do for others, what you can contribute to the " +
        "enterprise as a whole.", "author": "Donald Knuth"},
    {"text": "Science is what we understand well enough to explain to a computer. Art is everything else we do.", "author": "Donald Knuth"},
    {"text": "A few first rate research papers are preferable to a large number that are poorly conceived or half-finished. The latter are no " +
        "credit to their writers and a waste of time to their readers.", "author": "Claude Shannon"},
    {"text": "A mathematician, like a painter or a poet, is a maker of patterns. If his patterns are more permanent than theirs, it is because " +
        "they are made with ideas.", "author": "G. H. Hardy"},
    {"text": "The fundamental cause of the trouble is that in the modern world the stupid are cocksure while the intelligent are full of " +
        "doubt.", "author": "Bertrand Russell"},
    {"text": "Most people would sooner die than think; in fact, they do so.", "author": "Bertrand Russell"},
    {"text": "But every error is due to extraneous factors (such as emotion and education); reason itself does not " +
        "err.", "author": "Kurt G\u00f6del"},
    {"text": "Either mathematics is too big for the human mind, or the human mind is more than a machine.", "author": "Kurt G\u00f6del"},
    {"text": "If numbers aren't beautiful, I don't know what is.", "author": "Paul Erd\u0151s"},
    {"text": "In these days the angel of topology and the devil of abstract algebra fight for the soul of each individual mathematical " +
        "domain.", "author": "Hermann Weyl"},
    {"text": "Symmetry is a vast subject, significant in art and nature. Mathematics lies at its root, and it would be hard to find a better one " +
        "on which to demonstrate the working of the mathematical intellect.", "author": "Hermann Weyl"},
    {"text": "Preserve my memory, since fate has not given me life enough for the country to know my name.", "author": "\u00c9variste Galois"},
    {"text": "People almost invariably arrive at their beliefs not on the basis of proof but on the basis of what they find " +
        "attractive.", "author": "Blaise Pascal"},
    {"text": "The entire method consists in the order and arrangement of the things to which the mind's eye must turn so that we can discover " +
        "some truth.", "author": "Ren\u00e9 Descartes"},
    {"text": "In order to seek truth, it is necessary once in the course of our life, to doubt, as far as possible, of all " +
        "things.", "author": "Ren\u00e9 Descartes"},
    {"text": "There does not exist a category of science to which one can give the name applied science. There are sciences and the applications " +
        "of science, bound together as the fruit of the tree which bears it.", "author": "Louis Pasteur"},
    {"text": "Let me tell you the secret that has led me to my goal. My strength lies solely in my tenacity.", "author": "Louis Pasteur"},
    {"text": "Science and everyday life cannot and should not be separated.", "author": "Rosalind Franklin"},
    {"text": "There are two possible outcomes: if the result confirms the hypothesis, then you've made a measurement. If the result is contrary " +
        "to the hypothesis, then you've made a discovery.", "author": "Enrico Fermi"},
    {"text": "There are no secrets about the world of nature. There are secrets about the thoughts and intentions of " +
        "men.", "author": "Robert Oppenheimer"},
    {"text": "Science is not everything, but science is very beautiful.", "author": "Robert Oppenheimer"},
    {"text": "I have always wanted to know as much as possible about the world.", "author": "Linus Pauling"},
    {"text": "Only if we understand can we care. Only if we care will we help. Only if we help shall they be saved.", "author": "Jane Goodall"},
    {"text": "We have stone age emotions, medieval institutions and god-like technology.", "author": "E. O. Wilson"},
    {"text": "It takes intellectual courage to kick yourself out of your emotional incredulity and persuade yourself that there is no other " +
        "rational choice.", "author": "Richard Dawkins"},
    {"text": "Science is the one human activity that is truly progressive.", "author": "Edwin Hubble"},
    {"text": "Eventually, we reach the utmost limits of our telescopes. There, we measure shadows and search among ghostly errors of measurement " +
        "for landmarks that are scarcely more substantial.", "author": "Edwin Hubble"},
    {"text": "The history of astronomy is a history of receding horizons.", "author": "Edwin Hubble"},
    {"text": "Science is competitive, aggressive, demanding. It is also imaginative, inspiring, uplifting.", "author": "Vera Rubin"},
    {"text": "Science progresses best when observations force us to alter our preconceptions.", "author": "Vera Rubin"},
    {"text": "The laws of nature are constructed in such a way as to make the universe as interesting as possible.", "author": "Freeman Dyson"},
    {"text": "There is a great satisfaction in building good tools for other people to use.", "author": "Freeman Dyson"},
    {"text": "It is characteristic of all deep human problems that they are not to be approached without some humor and some " +
        "bewilderment.", "author": "Freeman Dyson"},
    {"text": "The miracle of the appropriateness of the language of mathematics for the formulation of the laws of physics is a wonderful gift " +
        "which we neither understand nor deserve.", "author": "Eugene Wigner"},
    {"text": "In science, it is not speed that is the most important. It is the dedication, the commitment, the interest and the will to know " +
        "something and to understand it \u2014 these are the things that come first.", "author": "Eugene Wigner"},
    {"text": "Where in the Schr\u00f6dinger equation do you put the joy of being alive?", "author": "Eugene Wigner"},
    {"text": "Elementary particles are terribly boring, which is one reason why we're so interested in them.", "author": "Steven Weinberg"},
    {"text": "Typing is no substitute for thinking.", "author": "Richard Hamming"},
    {"text": "I've always been more interested in the future than in the past.", "author": "Grace Hopper"},
    {"text": "When there's a will to fail, obstacles can be found.", "author": "John McCarthy"},
    {"text": "He who refuses to do arithmetic is doomed to talk nonsense.", "author": "John McCarthy"},
    {"text": "The best way to predict the future is to invent it.", "author": "Alan Kay"},
    {"text": "People who are really serious about software should make their own hardware.", "author": "Alan Kay"},
    {"text": "A change in perspective is worth 80 IQ points.", "author": "Alan Kay"},
    {"text": "Technology is anything that wasn't around when you were born.", "author": "Alan Kay"},
    {"text": "Mathematics is primarily a tool for human thought.", "author": "William Thurston"},
    {"text": "The most important thing about mathematics is how it resides in the human brain.", "author": "William Thurston"},
    {"text": "The moving power of mathematical invention is not reasoning, but imagination.", "author": "Augustus De Morgan"},
    {"text": "The lowest steps of the ladder are as useful as the highest.", "author": "Augustus De Morgan"},
    {"text": "How many theorems in geometry which have seemed at first impracticable are in time successfully worked out!", "author": "Archimedes"},
    {"text": "Those who claim to discover everything but produce no proofs of the same may be confuted as having actually pretended to discover " +
        "the impossible.", "author": "Archimedes"},
    {"text": "Reason is immortal, all else mortal.", "author": "Pythagoras"},
    {"text": "Shun those studies in which the work that results dies with the worker.", "author": "Leonardo da Vinci"},
    {"text": "Whoever in discussion adduces authority uses not intellect but rather memory.", "author": "Leonardo da Vinci"},
    {"text": "The monuments of wit survive the monuments of power.", "author": "Francis Bacon"},
    {"text": "In science we must all submit not to what seems to us attractive from one point of view or another, but to what represents an " +
        "agreement between theory and experiment.", "author": "Dmitri Mendeleev"},
    {"text": "I wish to establish some sort of system not guided by chance but by some sort of definite and exact " +
        "principle.", "author": "Dmitri Mendeleev"},
    {"text": "The system of particles always changes from an improbable to a probable state.", "author": "Ludwig Boltzmann"},
    {"text": "Physics has in the main contented itself with studying the abridged edition of the book of nature.", "author": "Arthur Eddington"},
    {"text": "We do not argue with the critic who urges that the stars are not hot enough for this process; we tell him to go and find a hotter " +
        "place.", "author": "Arthur Eddington"},
    {"text": "It is impossible to trap modern physics into predicting anything with perfect determinism because it deals with probabilities from " +
        "the outset.", "author": "Arthur Eddington"},
    {"text": "We used to think that if we knew one, we knew two, because one and one are two. We are finding that we must learn a great deal " +
        "more about \"and\".", "author": "Arthur Eddington"},
    {"text": "When I was young, the old regarded me as an outrageous young fellow, and now that I'm old the young regard me as an outrageous old " +
        "fellow.", "author": "Fred Hoyle"},
    {"text": "There is a coherent plan to the universe, though I don't know what it's a plan for.", "author": "Fred Hoyle"},
    {"text": "If the names are unknown knowledge of the things also perishes.", "author": "Carl Linnaeus"},
    {"text": "Our imagination is struck only by what is great; but the lover of natural philosophy should reflect equally on little " +
        "things.", "author": "Alexander von Humboldt"}
];

// A step coprime with the count walks every quote once per cycle, and not in the list's by-author order.
function gcd(a, b) {
    console.assert(a > 0, "gcd: a count of nothing", a);
    console.assert(b >= 0, "gcd: a negative count", b);
    let divisor = a;
    let rest = b;
    while (rest !== 0)
        [divisor, rest] = [rest, divisor % rest];
    console.assert(a % divisor === 0, "gcd: no divisor of the first", divisor);
    return divisor;
}

function step(n) {
    console.assert(Number.isInteger(n), "step: the count is no integer", n);
    let s = 17;
    while (gcd(s, n) !== 1)
        s += 1;
    console.assert(s < 17 + n, "step: n steps in a row share a factor with n", s);
    return s;
}

// The same quote all day: the local calendar day since the epoch picks it, from list (desktop_quotes_file) or QUOTES.
function forDate(date, list) {
    const quotes = list && list.length > 0 ? list : QUOTES;
    const day = Math.floor((date.getTime() - date.getTimezoneOffset() * 60000) / 86400000);
    const n = quotes.length;
    console.assert(Number.isInteger(day), "forDate: the date is no date", day);
    console.assert(n > 0, "forDate: no quote to pick from", n);
    const quote = quotes[(((day * step(n)) % n) + n) % n];
    console.assert(!!quote, "forDate: the day points past the last quote", day);
    return quote;
}

// The {text, author} entries of a parsed quotes file; anything else is left out.
function fromList(parsed) {
    if (!Array.isArray(parsed))
        return [];
    return parsed.filter(q => q && typeof q.text === "string" && q.text.trim() !== "")
        .map(q => ({"text": q.text.trim(), "author": typeof q.author === "string" ? q.author.trim() : ""}));
}
