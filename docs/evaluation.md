# Recognition checks

These small tests used earlier local builds. The results describe those runs only. The video replay tests in [the contributor guide](../CONTRIBUTING.md) check both the text and the number of updates.

The following checks used one Mac. These small samples do not predict accuracy for a new speaker. A muted video shows someone who spoke aloud. A silent clip shows someone who mouthed the words without sound.

| Real-time replay | First words | Updates before stop | Last words after stop |
| --- | ---: | ---: | ---: |
| English, 4.0 s clip | 1.22 s | 4 | 0.15 s |
| Spanish, 5.0 s clip | 3.81 s | 2 | 0.46 s |

These checks used a muted video in place of the camera. The test sent the shortcut events to the app and used a local Mac text view in place of another app. It started the clip three seconds after launch. Times start at the first frame. The English example matched the reference. The Spanish example missed the opening “Y”.

In an isolated Orca terminal, **Ctrl P** started and stopped a replay of the muted English clip. The prompt received three updates before stop. The last words arrived 0.15 seconds after stop. The text received by the terminal and the line on screen both matched the sentence. A separate check sent six groups of English and Spanish text with accents and punctuation.

Other checks used **⌘P** with focused fields in a native Mac app and a Chromium rich-text editor. WebKit text areas and rich-text editors also accepted successive updates.

| Additional recognition checks | Result |
| --- | --- |
| 20 English LRS3 clips | 40 word edits across 132 reference words with complete clips. A simulation of live updates needed 39. |
| 20 muted Spanish clips | 89 edits across 143 reference words with complete clips. A simulation of live updates needed 87. |
| 63 silently mouthed English clips | 579 edits across 648 reference words with complete clips. A simulation of live updates needed 590. |

The free dictation checks used prepared mouth crops. The simulation compared predictions every ten frames. It left earlier words in place and skipped previews that would arrive after the clip ended. The results show why free dictation needs review, especially for silent speech.

The silent English videos show only the lips. Those checks used rescaled and padded crops directly in the recognizer. The full-face video tests used Vision. Neither test measures the user's live camera.

## Saved phrases

This check used silent English clips from ten speakers in the TaL corpus. Each clip ran against 20 random lists of 50 phrases that contained the sentence, and 20 that did not. We chose the rule on five other speakers and ran this test once. The table compares the matcher in 0.4.0 with the new one, which is not in 0.4.0. Both use the same model.

| Silent clips | Typed correctly | Typed a wrong phrase | Typed a phrase when the list did not contain the sentence |
| --- | ---: | ---: | ---: |
| 90 full sentences, 0.4.0 | 58% | 10% | 20% |
| 90 full sentences, new | 97% | under 1% | 6% |
| 809 pieces of two to four words, 0.4.0 | 28% | 20% | 32% |
| 809 pieces of two to four words, new | 41% | under 1% | 3% |

Comilla skips the remaining clips. Long phrases work better: the new matcher typed 14% of the two-word pieces, 44% of the three-word pieces and 66% of the four-word pieces. The pieces come from full sentences, and the lists held only pieces with the same number of words. A short phrase that someone mouths alone can give a different result.

Results differ between people: 84% to 100% for sentences and 24% to 51% for pieces. The lists reuse the same 90 recordings, so small differences mean little. For two-word pieces, the new matcher types fewer wrong phrases but no more correct ones. No list held another piece of the same sentence. Avoid saved phrases that contain each other. They cause more wrong matches.

The speakers are adults from England and Scotland who can also speak aloud. They read each sentence from a prompt. The camera showed only the lips, from close up. We have not tested this with a webcam, with deaf people or with people who have no voice. Their results can be much worse.

A Spanish check used 67 muted clips from two speakers and two lists of 33 and 34 phrases. The new matcher typed 59 correctly and none wrong. The one in 0.4.0 typed 51 correctly and two wrong. When the list did not contain the sentence, they typed a phrase in four and eight clips. These speakers spoke aloud. The sample is too small to prove a difference.

A match with 50 phrases took about 0.3 seconds on one M5 Pro Mac.

The matcher scores each phrase twice: with the clip, and with a plain gray video of the same length. The difference shows how much the lips support the phrase. Without it, common words win too often.

## FLARE

This check compares the standard English model with the [FLARE file that we trained for Comilla](models.md#flare). The app does not include or download that file. Both models ran in the app's own engine, with complete muted clips and no word lists. We did not train on any of these people.

| Clips | Standard model | FLARE | Change (95% range) | Fully correct, standard and FLARE |
| --- | ---: | ---: | ---: | ---: |
| Conversations, 528 clips of 40 people | 33.3% | 26.7% | −6.6 (−9.1 to −4.5) | 62, 92 |
| Talks to a camera, 515 clips of 47 people | 32.6% | 27.4% | −5.2 (−7.0 to −3.4) | 33, 59 |
| Talks to a camera, 181 clips of 14 other people | 37.7% | 31.5% | −6.2 (−9.7 to −2.9) | 13, 18 |
| Interviews and lectures, 240 clips of 17 people | 39.3% | 31.7% | −7.6 (−11.8 to −3.9) | 34, 36 |
| Studio sentences, spoken aloud, 60 clips of 5 people | 43.0% | 22.6% | −20.4 (−31.3 to −10.5) | 11, 25 |
| Studio sentences, silent, 45 clips of 5 people | 85.0% | 54.9% | −30.1 (−39.2 to −20.5) | 1, 2 |
| 150 LRS3 clips | 26.6% | 24.1% | −2.6 (−6.5 to +1.2) | 49, 61 |

The numbers are word error rates. We used the same clips to choose between versions of the model, so expect somewhat worse results for new people. Speech recognizers wrote the reference text of the conversations, talks, interviews and lectures. They also make mistakes. The LRS3 difference is within chance.

The studio camera is so close that the picture does not show the whole face. Our first studio clips had the mouth 8 to 12 pixels too high. The studio rows use corrected clips. With the first clips, the standard model got 46.3% and 90.2%, and FLARE got 21.9% and 52.7%. The saved phrase checks below still use the first clips.

**Silent speech stays difficult.** FLARE still gets more than half of the silent words wrong. Use [saved phrases](guide.md#saved-phrases) for silent sentences.

| Other checks | Standard model | FLARE |
| --- | ---: | ---: |
| Saved phrases, 45 silent sentences in lists of 50 | 44 correct, 0 wrong | 45 correct, 0 wrong |
| Saved phrases, 180 tries without the sentence in the list | 2 typed | 0 typed |
| Vocabulary, 56 listed words in 150 LRS3 clips | 46 found, 5 added by mistake | 47 found, 2 added by mistake |
| Memory after 65 reads | 1.1 GB | 1.3 GB |
| Last read of an LRS3 clip, with other work on the GPU | 0.3 s | 0.4 s |

The saved phrase sentences come from the five people that we also used to choose the matching rule. In the live test with the public English clip, FLARE wrote “paradise paper” in place of “paradise papers”.

## Vocabulary

This check used 150 muted LRS3 clips and a list of 50 less common words from them. The list contained 53 of the spoken words. We chose the strength of the vocabulary on 150 other clips. Blurred clips imitate harder conditions. They do not replace a test with silent speech.

| Clips | Listed words found | Listed words added by mistake | Word error rate |
| --- | ---: | ---: | ---: |
| Without vocabulary | 36 of 53 | 0 | 27.0% |
| With vocabulary | 43 of 53 | 5 | 25.9% |
| Blurred, without vocabulary | 14 of 53 | 3 | 71.8% |
| Blurred, with vocabulary | 22 of 53 | 21 | 69.7% |

A list of 25 technical terms that nobody said added none of them to the 150 clear clips. We have no clips of people who say technical terms.

## Your face

This check used the standard English model of 0.4.0. For each person, the model learned from about 40 sentences and then read other sentences of the same person. We chose the method on 35 of the conversation speakers. The other people are new.

| Clips | Before | After | Change (95% range) | People with fewer and more errors |
| --- | ---: | ---: | ---: | ---: |
| Studio sentences, silent, 24 people | 82.9% | 67.6% | −15.2 (−19.9 to −10.8) | 23, 1 |
| Studio sentences, spoken aloud, 24 people | 54.5% | 33.6% | −20.9 (−24.9 to −17.3) | 24, 0 |
| Conversations, 29 new people, on another recording | 32.7% | 30.9% | −1.8 (−3.7 to −0.1) | 16, 12 |
| Conversations, 35 people that we also used to choose the method | 30.5% | 27.0% | −3.5 (−5.7 to −1.7) | 28, 7 |
| One studio speaker, silent, on other days | 55.1% | 37.8% | −17.3 (−22.6 to −13.0) | |
| The same speaker, learning from silent sentences only | 54.6% | 33.8% | −20.8 (−23.3 to −18.5) | |

The numbers are word error rates. The app’s own engine learned in the first two rows and the last row. A research version of the same method gave the other rows. On the 24 studio speakers, both versions are level. The studio speakers read from a screen, as in Comilla. They learned and tested in one session, so expect a smaller gain on another day. In the conversations, the largest loss of one person was 3.4 points.

Learning takes about 100 seconds and 3 GB of memory on an M5 Pro Mac. For one speaker, saved phrases and vocabulary worked at least as well with the learned face.

**Silent speech stays difficult.** Two of three silent words of the 24 studio speakers were still wrong after learning. We have not tested this with a Mac camera, with deaf people or with people who have no voice.

## Evaluation material

The build contains no test footage. The test script uses a [TorchAudio face clip](https://download.pytorch.org/torchaudio/doc-assets/avsr/original.gif), the [MultiVSR English example](https://github.com/Sindhu-Hegde/multivsr) and [Wikitongues, Azariah speaking Spanish](https://commons.wikimedia.org/wiki/File:WIKITONGUES-_Azariah_speaking_Spanish.webm). The Spanish test excerpt runs from 6.689 to 11.769 seconds. The script resizes it and samples it at 25 fps.

Additional checks used [Wikitongues, Regina speaking Spanish](https://commons.wikimedia.org/wiki/File:WIKITONGUES-_Regina_speaking_Spanish.webm), [LRS3 test clips](https://huggingface.co/datasets/mattymchen/lrs3-test) and the [TaL corpus](https://ultrasuite.github.io/data/tal_corpus/). Both Wikitongues videos are by Wikitongues via Wikimedia Commons under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). The checks used cropped excerpts. See Ribeiro et al. (2021), *TaL: a synchronised multi-speaker corpus of ultrasound tongue imaging, audio, and lip videos*, IEEE SLT.
