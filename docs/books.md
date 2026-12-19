# Books

On Mac, drop a DRM-free EPUB onto the Deepwell window or Dock icon, or use Open With in Finder. Deepwell picks a default from the metadata, such as an ISBN, an ISSN, or a dated issue title. Choose Book or Magazine issue and click Import. The magazine option uses the usual article splitter. PDFs go straight to magazine import.

Deepwell reads a book's spine in order and splits spine documents at table of contents anchors. It converts each chapter to Markdown locally and copies out its images. The library lists one Book item. Search matches chapter text under the book's title, and the chapter picker opens one chapter at a time. If you import the same book file again, Deepwell opens the existing item. An unreadable EPUB or an EPUB with encrypted content produces an error before any files are written.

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
