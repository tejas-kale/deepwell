# Books

On Mac, drop a DRM-free EPUB onto the Deepwell window or Dock icon, or use Open With in Finder. Deepwell picks a default from the metadata, such as an ISBN, an ISSN, or a dated issue title. Choose Book or Magazine issue and click Import. The magazine option uses the usual article splitter. PDFs go straight to magazine import.

Deepwell reads a book's spine in order and splits spine documents at table of contents anchors. It converts each chapter to Markdown locally and copies out its images. The library lists one Book item. Search matches chapter text under the book's title, and the chapter picker opens one chapter at a time. If you import the same book file again, Deepwell opens the existing item. An unreadable EPUB or an EPUB with encrypted content produces an error before any files are written.

## Importing on iPhone and iPad

Share an EPUB from Files, Books or Mail and choose Deepwell. The share sheet suggests Book or Magazine issue from the EPUB metadata. Check the choice before tapping Save.

Open Deepwell to import a book on your device. Conversion needs no model, and the book is available in Library under the Book filter as soon as the import finishes. The phone queues tagging for the books it imports. Sharing the same EPUB again opens the existing book. If the file is encrypted or unreadable, Deepwell shows the file name and the reason it couldn't import it.

Choose Magazine issue for an EPUB you want the Mac to split into articles. The phone hands PDFs off to the Mac the same way.

## Storage

The book ID is the first 16 hex characters of the original EPUB's SHA-256. A library stores these files for each book.

| Path | Contents |
| --- | --- |
| `books/<id>.md` | Item frontmatter, including `type: book` and `issue_id`, with a short opening excerpt in the body for tagging |
| `books/<id>/NN-<slug>.md` | Chapter Markdown without frontmatter |
| `books/<id>/images/` | EPUB images at their original paths within the archive |
| `books/<id>/original.epub` | The original EPUB |

The frontmatter's `book` field is a JSON mapping with the EPUB description and subjects, and an ordered array of chapters. Each chapter records its title, file name and word count. Tag edits keep this field. The index reads the listed chapter files and stores their text under the book item. When iCloud delivers the chapter files after the item file, the index updates as the chapters arrive.

## Tagging

The background tagger reads the title, author, description, subjects, chapter titles and up to 2,000 words from the first reading chapter. It skips common front matter such as the cover, title page, copyright page and contents. The tagging request puts all of this in a quoted JSON object. The tagger saves the tags on the book item, and the weekly menu leaves books out.

## Reading

On Mac, iPhone and iPad, use the chapter menu to see the chapter titles and jump to a chapter. The menu shows the current chapter. Use Previous chapter at the top or Next chapter at the bottom to move between adjacent chapters.

Deepwell saves the chapter and your place in it after you pause scrolling. Closing the reader also saves any pending change. When you open the book again, Deepwell returns to that chapter and scrolls to the saved place. The library shows progress from the words before that position divided by the total chapter word count. The reader estimates the time left from the remaining words.

Opening an unread book marks it Reading. Scrolling to the end of the last chapter or marking the book Done records the finish date. If the last chapter fits on the screen, you can use Finish book at the bottom. Marking a book Unread clears the finish date and returns to the start.

Deepwell saves the location in the item file's `book_position` frontmatter field. The JSON mapping records the zero-based `chapter` and, within the text, the zero-based `block`, the `fraction` through that block and the estimated `word_offset` within the chapter. The item file syncs through iCloud. Reading leaves the chapter files untouched.

On iPhone and iPad, opening a chapter asks iCloud to download it if necessary. The reader shows a loading message while it waits. When the item file has synced, opening the book on another device resumes from the saved place.
