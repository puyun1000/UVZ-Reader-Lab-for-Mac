// SPDX-License-Identifier: GPL-2.0-or-later
// Use the bundled DjVuLibre to replace page components without rebuilding
// the directory IDs or re-encoding the untouched pages.
#include "config.h"
#include "ByteStream.h"
#include "DataPool.h"
#include "DjVmDoc.h"
#include "DjVmNav.h"
#include "GException.h"
#include "GURL.h"
#include "IFFByteStream.h"
#include <cstdio>
#include <fstream>
#include <set>
#include <string>
#include <vector>
#ifdef HAVE_NAMESPACES
using namespace DJVU;
#endif

// A page manifest lists one-based source indices. Negative entries refer to
// newly generated independent components. Keep shared dictionaries and page IDs.
static void reorder(const GP<DjVmDoc> &book, const GP<DataPool> &input, bool single,
                    const std::string &folder, const char *output) {
    const GP<DjVmDoc> result(DjVmDoc::create());
    const GP<DjVmDir> dir(book->get_djvm_dir());
    std::set<std::string> used;
    std::vector<GP<DjVmDir::File> > pages;
    for (int i=0; !single && i<dir->get_files_num(); ++i) {
        const GP<DjVmDir::File> f(dir->pos_to_file(i));
        if (!f) G_THROW("Invalid file");
        used.insert((const char *)f->get_load_name());
        used.insert((const char *)f->get_save_name());
        if (f->is_page()) pages.push_back(f);
        else if (!f->is_thumbnails()) result->insert_file(f,book->get_data(f->get_load_name()));
    }
    std::ifstream sequence((folder+"/order.txt").c_str());
    int index, count=0, serial=0;
    while (sequence >> index) {
        if (++count>100000 || index==0 || index < -100000 || index > (single ? 1 : (int)pages.size()))
            G_THROW("Invalid page index");
        if (index>0 && !single) {
            const GP<DjVmDir::File> f(pages[index-1]);
            result->insert_file(f,book->get_data(f->get_load_name()));
        } else {
            std::string name;
            do { name="readerlab-"+std::to_string(++serial)+".djvu"; }
            while (!used.insert(name).second);
            const std::string file=folder+"/insert-"+std::to_string(-index)+".djvu";
            const GP<DataPool> data(index>0 ? input : DataPool::create(GURL::Filename::UTF8(file.c_str())));
            if (data->get_length()<=4 || data->get_length()>0xffffff) G_THROW("Invalid page size");
            result->insert_file(data,DjVmDir::File::PAGE,name.c_str(),name.c_str(),name.c_str());
        }
    }
    if (!sequence.eof() || !count) G_THROW("Invalid page manifest");
    result->write(ByteStream::create(GURL::Filename::UTF8(output),"wb"));
}

int main(int argc, char **argv) {
    if (argc != 4 && (argc != 5 || std::string(argv[4])!="reorder")) return 2;
    G_TRY {
        const GURL::Filename::UTF8 source(argv[1]);
        const GP<DataPool> input(DataPool::create(source));
        const GP<DjVmDoc> book(DjVmDoc::create());


        // DjVmDoc loads the directory and components; carry over the NAVM chunk separately.
        const GP<IFFByteStream> iff(IFFByteStream::create(input->get_stream()));
        GUTF8String id;
        iff->get_chunk(id);
        if (argc==5 && id=="FORM:DJVU") {
            reorder(book,input,true,argv[2],argv[3]);return 0;
        }
        book->read(input);
        if (argc==5) {reorder(book,input,false,argv[2],argv[3]);return 0;}
        if (id != "FORM:DJVM") G_THROW("Expected a bundled DjVu document");
        while (iff->get_chunk(id)) {
            if (id == "NAVM") {
                const GP<DjVmNav> nav(DjVmNav::create());
                nav->decode(iff->get_bytestream());
                book->set_djvm_nav(nav);
                break;
            }
            if (id.substr(0, 5) == "FORM:") break;
            iff->close_chunk();
        }

        const GP<DjVmDir> directory(book->get_djvm_dir());
        const int files = directory->get_files_num();
        std::vector<GUTF8String> thumbnails;
        long long payloadSize = 0;
        for (int position = 0; position < files; ++position) {
            const GP<DjVmDir::File> file(directory->pos_to_file(position));
            if (!file) G_THROW("Invalid bundled directory record");
            if (file->is_thumbnails()) {
                thumbnails.push_back(file->get_load_name());
                continue;
            }
            payloadSize += file->size;
            if (!file->is_page()) continue;
            const std::string path = std::string(argv[2]) + "/page-" +
                std::to_string(file->get_page_num() + 1) + ".djvu";
            if (!std::ifstream(path.c_str()).good()) continue;
            const GP<DataPool> replacement(DataPool::create(GURL::Filename::UTF8(path.c_str())));
            const int length = replacement->get_length();
            if (length <= 4 || length > 0xffffff) G_THROW("Adjusted page exceeds the DjVu directory entry limit");
            payloadSize += length - 4 - file->size;
            // Capture the directory record before deleting it. Keep filenames and titles
            // because bookmarks and hyperlinks may refer to page IDs rather than numbers.
            const GUTF8String name = file->get_save_name();
            const GUTF8String loadName = file->get_load_name();
            const GUTF8String title = file->get_title();
            book->delete_file(loadName);
            book->insert_file(replacement, DjVmDir::File::PAGE, loadName, name, title, position);
        }
        if (payloadSize > 2000000000LL) G_THROW("Adjusted DjVu is too large");
        for (const auto &thumbnail : thumbnails) book->delete_file(thumbnail);
        book->write(ByteStream::create(GURL::Filename::UTF8(argv[3]), "wb"));
        return 0;
    } G_CATCH(error) {
        std::fprintf(stderr, "%s\n", error.get_cause());
        return 1;
    } G_ENDCATCH;
    return 1;
}
