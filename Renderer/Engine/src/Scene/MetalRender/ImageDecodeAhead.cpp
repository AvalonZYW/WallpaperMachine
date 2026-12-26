#include "ImageDecodeAhead.hpp"

#include "Image.hpp"
#include "Interface/IImageParser.h"

#include <algorithm>
#include <utility>

namespace wallpaper::metal
{

ImageDecodeAhead::ImageDecodeAhead(IImageParser& parser, std::vector<std::string> names, std::size_t threads)
    : m_parser(parser), m_names(std::move(names)), m_ahead_limit(std::max<std::size_t>(threads, 1))
{
    for (const auto& name : m_names) m_entries.try_emplace(name);
    const std::size_t count = std::min(m_ahead_limit, m_entries.size());
    m_threads.reserve(count);
    for (std::size_t i = 0; i < count; ++i) m_threads.emplace_back([this] { work(); });
}

ImageDecodeAhead::~ImageDecodeAhead()
{
    {
        std::scoped_lock lock(m_mutex);
        m_stopping = true;
    }
    m_changed.notify_all();
    for (auto& thread : m_threads) thread.join();
}

void ImageDecodeAhead::work()
{
    std::unique_lock lock(m_mutex);
    while (true) {
        m_changed.wait(lock, [this] {
            return m_stopping || m_next >= m_names.size() || m_ahead < m_ahead_limit;
        });
        if (m_stopping || m_next >= m_names.size()) return;
        const std::string& name  = m_names[m_next++];
        Entry&             entry = m_entries.find(name)->second;
        if (entry.stage != Stage::Waiting) continue;
        entry.stage = Stage::Decoding;
        ++m_ahead;
        lock.unlock();
        auto image = m_parser.Parse(name);
        lock.lock();
        entry.image = std::move(image);
        entry.stage = Stage::Ready;
        m_changed.notify_all();
    }
}

std::shared_ptr<Image> ImageDecodeAhead::take(const std::string& name)
{
    // The map itself does not change once it is made, only its entries do.
    const auto found = m_entries.find(name);
    if (found == m_entries.end()) return m_parser.Parse(name);
    Entry&           entry = found->second;
    std::unique_lock lock(m_mutex);
    const bool       begun = entry.stage == Stage::Decoding || entry.stage == Stage::Ready;
    if (! begun) {
        entry.stage = Stage::Taken;
        lock.unlock();
        return m_parser.Parse(name);
    }
    m_changed.wait(lock, [&entry] { return entry.stage == Stage::Ready; });
    entry.stage = Stage::Taken;
    --m_ahead;
    auto image = std::move(entry.image);
    lock.unlock();
    m_changed.notify_all();
    return image;
}

} // namespace wallpaper::metal
