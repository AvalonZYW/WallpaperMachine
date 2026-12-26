// A scene that stays paused lets go of everything it is drawn with, and playing it again builds
// that back. What is held to here is that nothing of it is left meanwhile, and that the picture
// goes on as if the scene had never been paused: byte for byte against a run that was not,
// including scenes whose every frame starts from the one before.

#include <gtest/gtest.h>

#import <Metal/Metal.h>

#include "Interface/IImageParser.h"
#include "MetalRender/MetalRender.hpp"
#include "Scene/MetalRender/ImageDecodeAhead.hpp"
#include "Scene/MetalRender/MetalSharedImages.hpp"
#include "support/gpu_scene.hpp"
#include "support/pixels.hpp"
#include "support/scene_package.hpp"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <functional>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace
{
using namespace we_test;
using namespace std::chrono_literals;
using wallpaper::metal::ImageDecodeAhead;
using wallpaper::metal::SharedImageCache;

constexpr uint32_t kWidth  = 256;
constexpr uint32_t kHeight = 144;

/// A picture no two rows or columns of which are the same.
Image Gradient(uint32_t width, uint32_t height)
{
    Image image { width, height, std::vector<uint8_t>(std::size_t { width } * height * 4) };
    for (uint32_t y = 0; y < height; ++y) {
        for (uint32_t x = 0; x < width; ++x) {
            uint8_t* pixel = image.rgba.data() + (std::size_t { y } * width + x) * 4;
            pixel[0]       = static_cast<uint8_t>(x * 255 / width);
            pixel[1]       = static_cast<uint8_t>(y * 255 / height);
            pixel[2]       = static_cast<uint8_t>((x * 7 + y * 13) % 256);
            pixel[3]       = 255;
        }
    }
    return image;
}

/// A card that moves by a few pixels on every frame.
ImageLayer MovingCard(ScenePackage& package)
{
    ImageLayer card;
    card.id     = 1;
    card.name   = "card";
    card.model  = package.AddImageModel("card", package.AddTexture("gradient", Gradient(64, 64)));
    card.size   = { 48.0f, 48.0f };
    card.origin = { 40.0f, 72.0f, 0.0f };
    card.extra  = { { "origin", ScriptedValue("export function update(v) { v.x += 5; return v; }", "40 72 0") } };
    return card;
}

/// The moving card beside a layer that shows the frame before this one.
void MakeEchoScene(ScenePackage& package)
{
    ImageLayer echo;
    echo.id     = 2;
    echo.name   = "echo";
    echo.model  = package.AddImageModel("echo", "_rt_MipMappedFrameBuffer");
    echo.size   = { 120.0f, 66.0f };
    echo.origin = { 190.0f, 36.0f, 0.0f };
    package.SetProject();
    package.SetScene(SceneJson(SceneGeneral {}, { ImageLayerJson(MovingCard(package)), ImageLayerJson(echo) }));
}

/// The moving card over a canvas that is never cleared, so that it leaves a trail.
void MakeTrailScene(ScenePackage& package)
{
    SceneGeneral general;
    general.extra = { { "clearenabled", false } };
    package.SetProject();
    package.SetScene(SceneJson(general, { ImageLayerJson(MovingCard(package)) }));
}

/// The last frame before `interrupt` and the ones after it.
std::vector<Image> Play(const ScenePackage& package, GpuSceneOptions options,
                        const std::function<bool(GpuScene&)>& interrupt)
{
    GpuScene scene(package, options);
    EXPECT_TRUE(scene.ok()) << scene.error();
    std::vector<Image> frames;
    if (! scene.ok() || ! scene.Step(6)) return frames;
    frames.push_back(scene.Picture());
    EXPECT_TRUE(interrupt(scene)) << scene.error();
    for (int i = 0; i < 3; ++i) frames.push_back(scene.Run(1));
    return frames;
}

struct HistoryCase {
    const char* name;
    void (*make)(ScenePackage&);
    int msaa;
};

class SceneSuspensionHistory : public ::testing::TestWithParam<HistoryCase> {};

} // namespace

TEST(SceneSuspension, ASuspendedSceneHoldsNoTargetsBuffersOrPicturesAndComesBackWithTheSame)
{
    WE_SKIP_WITHOUT_METAL();
    ScenePackage package;
    ImageLayer   layer;
    layer.model   = package.AddImageModel("still", package.AddTexture("still", Gradient(kWidth, kHeight)));
    layer.effects = { EffectUse(package.AddTintEffect("warm"), { { "tint", "1 0.5 0.25" } }, 1) };
    package.SetProject();
    package.SetScene(SceneJson(SceneGeneral {}, { ImageLayerJson(layer) }));

    const uint64_t pictures_before = SharedImageCache::shared().liveBytes();
    GpuScene       scene(package);
    ASSERT_TRUE(scene.ok()) << scene.error();
    ASSERT_TRUE(scene.Step(3));
    auto&          render   = scene.renderer();
    const auto     picture  = scene.Picture().rgba;
    const uint64_t targets  = render.RenderTargetBytes();
    const uint64_t geometry = render.GeometryBufferBytes();
    const uint64_t pictures = SharedImageCache::shared().liveBytes();
    ASSERT_GT(targets, 0u);
    ASSERT_GT(geometry, 0u);
    ASSERT_GT(pictures, pictures_before);

    for (int pause = 0; pause < 3; ++pause) {
        SCOPED_TRACE("pause " + std::to_string(pause));
        ASSERT_TRUE(scene.Suspend()) << scene.error();
        EXPECT_EQ(render.RenderTargetBytes(), 0u);
        EXPECT_EQ(render.GeometryBufferBytes(), 0u);
        EXPECT_EQ(SharedImageCache::shared().liveBytes(), pictures_before);

        ASSERT_TRUE(scene.Resume()) << scene.error();
        ASSERT_TRUE(scene.Step(2)) << scene.error();
        EXPECT_EQ(scene.Picture().rgba, picture);
        EXPECT_EQ(render.RenderTargetBytes(), targets);
        EXPECT_EQ(render.GeometryBufferBytes(), geometry);
        EXPECT_EQ(SharedImageCache::shared().liveBytes(), pictures);
    }
}

TEST_P(SceneSuspensionHistory, FramesThatStartFromTheOneBeforeGoOnAsIfThereHadBeenNoPause)
{
    WE_SKIP_WITHOUT_METAL();
    ScenePackage package;
    GetParam().make(package);
    GpuSceneOptions options;
    options.width        = kWidth;
    options.height       = kHeight;
    options.quality.msaa = GetParam().msaa;

    const auto plain = Play(package, options, [](GpuScene&) { return true; });
    ASSERT_EQ(plain.size(), 4u);
    ASSERT_NE(plain[0].rgba, plain[1].rgba) << "nothing moves, so nothing is shown here";

    const std::vector<std::pair<const char*, std::function<bool(GpuScene&)>>> interruptions {
        { "suspended", [](GpuScene& scene) { return scene.Suspend() && scene.Resume(); } },
        { "suspended twice", [](GpuScene& scene) {
             return scene.Suspend() && scene.Resume() && scene.Suspend() && scene.Resume();
         } },
        // A script that changes the layers on its first tick back asks for a new graph
        // before anything was drawn with the one that brought the scene back.
        { "rebuilt before its first frame back", [](GpuScene& scene) {
             return scene.Suspend() && scene.Resume() && scene.Rebuild();
         } },
        { "suspended right after a rebuild", [](GpuScene& scene) {
             return scene.Rebuild() && scene.Suspend() && scene.Resume();
         } },
    };
    for (const auto& [what, interrupt] : interruptions) {
        SCOPED_TRACE(what);
        const auto frames = Play(package, options, interrupt);
        ASSERT_EQ(frames.size(), plain.size());
        for (std::size_t i = 0; i < plain.size(); ++i) {
            EXPECT_EQ(frames[i].rgba, plain[i].rgba) << "frame " << i << " after the pause";
        }
    }
}

INSTANTIATE_TEST_SUITE_P(Scenes, SceneSuspensionHistory,
                         ::testing::Values(HistoryCase { "Echo", &MakeEchoScene, 0 },
                                           HistoryCase { "Trail", &MakeTrailScene, 0 },
                                           HistoryCase { "TrailMultisampled", &MakeTrailScene, 4 }),
                         [](const auto& info) { return std::string(info.param.name); });

// ---- decoding ahead -----------------------------------------------------------------------

namespace
{

/// Hands out one picture per name, slowly, and notes how it was asked.
class SlowParser final : public wallpaper::IImageParser {
public:
    std::shared_ptr<wallpaper::Image> Parse(const std::string& name) override
    {
        const int now = ++running_;
        for (int seen = most_at_once_; now > seen && ! most_at_once_.compare_exchange_weak(seen, now);) {}
        std::this_thread::sleep_for(5ms);
        {
            std::scoped_lock lock(mutex_);
            ++parses_[name];
        }
        --running_;
        if (name == "broken") return nullptr;
        auto image = std::make_shared<wallpaper::Image>();
        image->key = name;
        return image;
    }
    wallpaper::ImageHeader ParseHeader(const std::string&) override { return {}; }

    int Parses(const std::string& name)
    {
        std::scoped_lock lock(mutex_);
        return parses_[name];
    }
    int Total()
    {
        std::scoped_lock lock(mutex_);
        int              total = 0;
        for (const auto& [name, count] : parses_) total += count;
        return total;
    }
    int MostAtOnce() const { return most_at_once_; }

private:
    std::mutex                 mutex_;
    std::map<std::string, int> parses_;
    std::atomic<int>           running_ { 0 };
    std::atomic<int>           most_at_once_ { 0 };
};

std::vector<std::string> Names(int count)
{
    std::vector<std::string> names;
    for (int i = 0; i < count; ++i) names.push_back("picture " + std::to_string(i));
    return names;
}

} // namespace

TEST(ImageDecodeAhead, GivesEachPictureOnceInWhateverOrderTheyAreTaken)
{
    SlowParser parser;
    auto       names = Names(24);
    names.push_back("broken");
    ImageDecodeAhead decodes(parser, names, 4);
    auto             order = names;
    std::rotate(order.begin(), order.begin() + 7, order.end());
    std::reverse(order.begin(), order.begin() + 5);
    for (const auto& name : order) {
        const auto image = decodes.take(name);
        EXPECT_EQ(parser.Parses(name), 1) << name;
        if (name == "broken") {
            EXPECT_EQ(image, nullptr);
        } else {
            ASSERT_NE(image, nullptr) << name;
            EXPECT_EQ(image->key, name);
        }
    }
    // What was not listed, and what was taken before, is decoded like without this.
    EXPECT_NE(decodes.take("another"), nullptr);
    EXPECT_NE(decodes.take(names.front()), nullptr);
    EXPECT_EQ(parser.Parses(names.front()), 2);
}

TEST(ImageDecodeAhead, NeverHoldsMorePicturesNobodyTookThanItHasThreads)
{
    SlowParser       parser;
    ImageDecodeAhead decodes(parser, Names(24), 3);
    std::this_thread::sleep_for(150ms);
    EXPECT_EQ(parser.Total(), 3) << "it decoded on with nobody taking anything";
    EXPECT_LE(parser.MostAtOnce(), 3);
    EXPECT_NE(decodes.take("picture 0"), nullptr);
    std::this_thread::sleep_for(100ms);
    EXPECT_EQ(parser.Total(), 4);
}

TEST(ImageDecodeAhead, GoingAwayDropsWhatWasNotTaken)
{
    SlowParser parser;
    { ImageDecodeAhead decodes(parser, Names(24), 4); }
    const int total = parser.Total();
    EXPECT_LE(total, 4);
    std::this_thread::sleep_for(50ms);
    EXPECT_EQ(parser.Total(), total) << "a thread outlived it";
}
