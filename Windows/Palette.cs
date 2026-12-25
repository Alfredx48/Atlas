#nullable enable

using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text.Json;

namespace Glowharp;

public sealed record Recipe(int Id, string Name, int Percent, string[] Colors, int? Kelvin, string Collection = "Originals")
{
    public byte[] Tone(int index, int count)
    {
        if (Kelvin is int kelvin)
        {
            return Palette.White(kelvin);
        }

        if (Colors is null || Colors.Length == 0)
        {
            throw new InvalidOperationException($"Recipe {Id} ({Name}) has no colors.");
        }

        int span = Math.Min(Colors.Length, Math.Max(1, count));
        int wrapped = ((index % span) + span) % span;
        double position = (double)wrapped / Math.Max(1, span - 1);
        int slot = (int)Math.Round(position * (Colors.Length - 1), MidpointRounding.AwayFromZero);
        return Palette.FromHex(Colors[slot]);
    }
}

public static class Palette
{
    private const string FallbackHex = "#FFC263";

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
    };

    // Common Hue Gamut C coordinates (matches Shared/LightLook.swift).
    private static readonly (double X, double Y)[] GamutC =
    [
        (0.692, 0.308),
        (0.17, 0.7),
        (0.153, 0.048),
    ];

    private static readonly Lazy<IReadOnlyList<Recipe>> RecipesLoader = new(LoadRecipes);

    public static IReadOnlyList<Recipe> Recipes => RecipesLoader.Value;

    public static byte[] FromHex(string hex)
    {
        ArgumentNullException.ThrowIfNull(hex);

        ReadOnlySpan<char> span = hex.AsSpan().Trim();
        if (span.Length > 0 && span[0] == '#')
        {
            span = span[1..];
        }

        if (span.Length != 6)
        {
            throw new FormatException($"Expected '#RRGGBB' hex color, got '{hex}'.");
        }

        double r = byte.Parse(span[0..2], NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
        double g = byte.Parse(span[2..4], NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
        double b = byte.Parse(span[4..6], NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);

        // Match App/GalleryRecipe.swift look(at:) RGB -> HSV at full value (V = 1).
        double peak = Math.Max(r, Math.Max(g, b));
        double delta = peak - Math.Min(r, Math.Min(g, b));
        double h = 0.0;
        if (delta > 0.0)
        {
            if (peak == r) h = (g - b) / delta;
            else if (peak == g) h = (b - r) / delta + 2.0;
            else h = (r - g) / delta + 4.0;
        }

        double hue = (h / 6.0 + 1.0) % 1.0;
        double saturation = peak == 0.0 ? 0.0 : delta / peak;

        // Match Shared/LightLook.swift tone: HSV(V=1) -> linear RGB -> Hue wide RGB D65 xy -> Gamut C.
        double lr = LinearChannel(5.0, hue, saturation);
        double lg = LinearChannel(3.0, hue, saturation);
        double lb = LinearChannel(1.0, hue, saturation);

        double x = 0.664511 * lr + 0.154324 * lg + 0.162028 * lb;
        double y = 0.283881 * lr + 0.668433 * lg + 0.047685 * lb;
        double z = 0.000088 * lr + 0.072310 * lg + 0.986039 * lb;
        double total = x + y + z;

        (double cx, double cy) = BoundGamutC(x / total, y / total);
        return Pair4((int)(cx * 65535.0), (int)(cy * 65535.0));
    }

    public static byte[] White(int kelvin)
    {
        double clamped = Math.Clamp(kelvin, 2000, 6500);
        int mired = (int)Math.Round(1_000_000.0 / clamped, MidpointRounding.AwayFromZero);
        return Pair(mired);
    }

    public static string ToHex(byte[] tone)
    {
        if (tone is null)
        {
            return FallbackHex;
        }

        if (tone.Length == 2)
        {
            int mired = Word(tone, 0);
            if (mired <= 0)
            {
                return FallbackHex;
            }

            // Match Shared/HueStatus.swift + Shared/Palette.swift white color rendering.
            double kelvin = Math.Clamp(1_000_000.0 / mired, 2000.0, 6500.0);
            double t = (kelvin - 2000.0) / 4500.0;
            return FormatRgb(1.0 - 0.30 * t, 0.64 + 0.23 * t, 0.26 + 0.74 * t);
        }

        if (tone.Length == 4)
        {
            int x = Word(tone, 0);
            int y = Word(tone, 2);
            if (y <= 0 || x + y > 65535)
            {
                return FallbackHex;
            }

            // Match Shared/HueStatus.swift inverse wide RGB D65 transform.
            double X = (double)x / y;
            double Z = (double)(65535 - x - y) / y;
            double red = Math.Max(0.0, 1.656492 * X - 0.354851 - 0.255038 * Z);
            double green = Math.Max(0.0, -0.707196 * X + 1.655397 + 0.036152 * Z);
            double blue = Math.Max(0.0, 0.051713 * X - 0.121364 + 1.011530 * Z);
            double peak = Math.Max(red, Math.Max(green, blue));
            if (peak <= 0.0)
            {
                return FallbackHex;
            }

            return FormatRgb(Gamma(red / peak), Gamma(green / peak), Gamma(blue / peak));
        }

        return FallbackHex;
    }

    private static IReadOnlyList<Recipe> LoadRecipes()
    {
        var recipes = new List<Recipe>();
        foreach (string file in new[] { "recipes.json", "ExtraScenes.json" })
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            recipes.AddRange(JsonSerializer.Deserialize<Recipe[]>(File.ReadAllText(path), JsonOptions)
                ?? throw new InvalidDataException($"Failed to deserialize '{path}'."));
        }
        return recipes.AsReadOnly();
    }

    private static double LinearChannel(double n, double hue, double saturation)
    {
        double k = (n + hue * 6.0) % 6.0;
        double v = 1.0 - saturation * Math.Max(0.0, Math.Min(k, Math.Min(4.0 - k, 1.0)));
        return v <= 0.04045 ? v / 12.92 : Math.Pow((v + 0.055) / 1.055, 2.4);
    }

    private static (double X, double Y) BoundGamutC(double x, double y)
    {
        (double X, double Y) best = (x, y);
        double distance = double.PositiveInfinity;
        bool outside = false;

        for (int i = 0; i < GamutC.Length; i++)
        {
            (double ax, double ay) = GamutC[i];
            (double bx, double by) = GamutC[(i + 1) % 3];
            double dx = bx - ax;
            double dy = by - ay;
            if (dx * (y - ay) - dy * (x - ax) < 0.0)
            {
                outside = true;
            }

            double t = Math.Clamp(((x - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy), 0.0, 1.0);
            double px = ax + t * dx;
            double py = ay + t * dy;
            double d = double.Hypot(px - x, py - y);
            if (d < distance)
            {
                best = (px, py);
                distance = d;
            }
        }

        return outside ? best : (x, y);
    }

    private static double Gamma(double c) =>
        c <= 0.0031308 ? 12.92 * c : 1.055 * Math.Pow(c, 1.0 / 2.4) - 0.055;

    private static string FormatRgb(double r, double g, double b)
    {
        byte rb = (byte)Math.Round(Math.Clamp(r, 0.0, 1.0) * 255.0, MidpointRounding.AwayFromZero);
        byte gb = (byte)Math.Round(Math.Clamp(g, 0.0, 1.0) * 255.0, MidpointRounding.AwayFromZero);
        byte bb = (byte)Math.Round(Math.Clamp(b, 0.0, 1.0) * 255.0, MidpointRounding.AwayFromZero);
        return $"#{rb:X2}{gb:X2}{bb:X2}";
    }

    private static int Word(byte[] bytes, int offset) =>
        bytes[offset] + (bytes[offset + 1] << 8);

    private static byte[] Pair(int value) =>
        [(byte)(value & 0xFF), (byte)((value >> 8) & 0xFF)];

    private static byte[] Pair4(int first, int second) =>
    [
        (byte)(first & 0xFF),
        (byte)((first >> 8) & 0xFF),
        (byte)(second & 0xFF),
        (byte)((second >> 8) & 0xFF),
    ];
}
