# What leaves your Mac

**Your eye feeds and numeric gaze coordinates stay on the Mac during tracking.** When you speak, Frisco can identify what you were looking at. The name, content and context of that target can be shared with a model. A file name, a selected paragraph or a table heading can itself be sensitive.

**Mouse mode.** `./run --mouse` leaves the cameras off, including background history. The pointer selects the same kinds of targets as gaze. A photo selected for a mouse-mode scan is processed by the local worker even if Astra is enabled for glasses. The selected image is held in memory for this project until cleared or replaced. The resulting model can persist. The command-line photo path may be visible in shell history. Use **… → Scan photo** to avoid that. Attaching an image to chat is different and can send the image to the provider.

## By action

| Action | Destination | What can be sent |
| --- | --- | --- |
| Send a message or use **Try with…** | Google Gemini, OpenAI or Anthropic Claude, depending on your selection | Your request, conversation history, supported attachments, relevant Canvas content, target references, tool results, page markup and rendered views for visual review. A different provider can receive earlier context. |
| Start dictation with **⌘⇧D** | Google Gemini, even when another provider handles chat | Live microphone audio while dictation is active. Esc can stow the draft but cannot recall audio already streamed. Return sends the resulting text to chat. |
| Search or open a web source | Google for search, and the websites contacted | A generated search query, requested URLs and normal network requests. Queries can reflect private details in your question. Relevant content can return to the chat provider. |
| Open a file | Local reader | File mode blocks page network access. A later question can send names, semantic targets, excerpts or field metadata. Attaching a file explicitly can send its contents. |
| Add a folder | Local file tools and your chat provider when used | Folder access lets the agent list, search and read supported files. Names, excerpts and computed results can enter context. Remove the folder from the project to revoke access. Closing a tab alone leaves the grant available. |
| Open or edit a website | Local project, its configured services and your chat provider | Frisco can start project code and write edits to disk. Pages can make network requests. Relevant source, styles, text and element information may be sent for an edit. Only open trusted projects. |
| Local 3D scan | Local reconstruction worker | The scan engine processes frames locally. The chat instruction can still go to a provider, along with the model name and description. Attachments follow the chat rules above. |
| Enable **Astra** under **Settings → 3D scans** | OpenAI, independently of your chat choice | During guidance, the scan request and up to 32 scene thumbnails per review. Final selection and reconstruction can use up to eight pairs of original and masked crops. Adding views can resend saved crops. Hands, text and bystanders may be visible. Each call can incur charges. Choose **Use local 3D scans** to switch back. |
| Start demo recording | Local disk | Both eyes, the outward view, detection data, gaze and synchronization markers. Stop recording and wait for the save notice. Treat these files as sensitive. |

A normal build downloads tools, packages and model assets from their hosts. These requests do not require camera access or a chat account. Coding agents used during setup have their own permissions and data policies.

## Local storage

- **Camera history.** When Frisco has focus and camera permission, the outward camera can keep up to ten seconds of recent frames in memory, capped at 300 frames or 24 MiB. An active scan can retain its own working set. Choose **Disable 10 s camera history** for this session. Explicit previews, dictation and scans can still use the camera.
- **Projects.** Under `~/Library/Application Support/Frisco/Workspace/`, projects can persist messages, attachments, drafts, file and folder references, generated artifacts, revisions and saved scan views. Recent gaze diagnostics include identifiers and timing. Quitting preserves projects. Edits to a trusted website also persist in its own folder.
- **Keys.** Settings writes plain text to `~/Library/Application Support/Frisco/.env` with owner-only permissions. Saved values override `GEMINI_API_KEY`, `OPENAI_API_KEY` and `ANTHROPIC_API_KEY`. Keep keys out of the repo, screenshots and agent chats.
- **Recordings.** Each take in `~/Movies/Frisco/` has three movies, a manifest and a timestamped timeline. These can outlive the project.
- **Models and tools.** Per-user model installations live in `Detectors/` and `Geometry/` alongside managed Python under the Frisco support directory. Camera assignments use macOS preferences. Removing the checkout leaves these files in place.

Review the provider account's retention and billing settings before sending sensitive material. Removing a local file cannot retract an earlier request.
