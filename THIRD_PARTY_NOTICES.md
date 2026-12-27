# Third-party notices

deskqa has no build dependencies. What it uses or learned from:

| What | Where from | Licence |
|---|---|---|
| Gemma 4 E2B Skyfall, the model behind `ask` and `icon`; downloaded by `deskqa-model`, not in this repository | [KamilPyc/gemma-4-E2B-skyfall-coreai](https://huggingface.co/KamilPyc/gemma-4-E2B-skyfall-coreai), a fine-tune of Google's Gemma 4 E2B | Apache-2.0 |
| `liblitert-lm.dylib` and `libLiteRtDispatch_AppleCoreAI.dylib`, which run it; downloaded the same way | [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) and LiteRT by Google | Apache-2.0 |
| The two questions put to the model, in `Sources/deskqa/LocalModel.swift`: it was trained on these words | [Skyfall](https://github.com/PycKamil/skyfall) by Kamil Pyć | MIT, below |

Earlier versions of deskqa were built on Skyfall, and the way native windows are read follows what it taught us.

## Skyfall

```
MIT License

Copyright (c) 2026 Kamil Pyć

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
