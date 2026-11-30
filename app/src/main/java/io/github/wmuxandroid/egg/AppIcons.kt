package io.github.wmuxandroid.egg

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import androidx.annotation.DrawableRes
import androidx.annotation.StringRes
import io.github.wmuxandroid.MainActivity
import io.github.wmuxandroid.R

/**
 * The launcher icons: one `<activity-alias>` per icon in AndroidManifest.xml (all targeting
 * MainActivity, only [DEFAULT] enabled in the manifest). Switching enables the chosen alias and
 * disables the others; notifications and explicit intents keep targeting MainActivity itself.
 */
enum class AppIcon(val id: String, val aliasSimpleName: String, @StringRes val label: Int, @DrawableRes val icon: Int) {
    DEFAULT("default", "IconDefault", R.string.icon_name_default, R.mipmap.ic_launcher),
    CUTE("cute", "IconCute", R.string.icon_name_cute, R.mipmap.ic_launcher_cute),
    COOL("cool", "IconCool", R.string.icon_name_cool, R.mipmap.ic_launcher_cool),
    GOLD("gold", "IconGold", R.string.icon_name_gold, R.mipmap.ic_launcher_gold),
    SILVER("silver", "IconSilver", R.string.icon_name_silver, R.mipmap.ic_launcher_silver),
    MACARON("macaron", "IconMacaron", R.string.icon_name_macaron, R.mipmap.ic_launcher_macaron),
    MINIMAL("minimal", "IconMinimal", R.string.icon_name_minimal, R.mipmap.ic_launcher_minimal),
    SPARKLE("sparkle", "IconSparkle", R.string.icon_name_sparkle, R.mipmap.ic_launcher_sparkle),
    NEON("neon", "IconNeon", R.string.icon_name_neon, R.mipmap.ic_launcher_neon),
    FLOWER("flower", "IconFlower", R.string.icon_name_flower, R.mipmap.ic_launcher_flower),
    FRUIT("fruit", "IconFruit", R.string.icon_name_fruit, R.mipmap.ic_launcher_fruit),
    ROBOT("robot", "IconRobot", R.string.icon_name_robot, R.mipmap.ic_launcher_robot),
    OTTER("otter", "IconOtter", R.string.icon_name_otter, R.mipmap.ic_launcher_otter),
    WHEAT("wheat", "IconWheat", R.string.icon_name_wheat, R.mipmap.ic_launcher_wheat),
    PIXEL("pixel", "IconPixel", R.string.icon_name_pixel, R.mipmap.ic_launcher_pixel),
    GALAXY("galaxy", "IconGalaxy", R.string.icon_name_galaxy, R.mipmap.ic_launcher_galaxy),
    OCEAN("ocean", "IconOcean", R.string.icon_name_ocean, R.mipmap.ic_launcher_ocean);

    /** The alias class name: same package as MainActivity (the manifest's ".IconXxx"). */
    val aliasClassName: String
        get() = MainActivity::class.java.name.substringBeforeLast('.') + "." + aliasSimpleName

    fun component(context: Context) = ComponentName(context.packageName, aliasClassName)
}

object AppIcons {
    /** The icon whose alias is enabled now (the manifest default when nothing was changed). */
    fun current(context: Context): AppIcon {
        val pm = context.packageManager
        for (icon in AppIcon.entries) {
            val state = try {
                pm.getComponentEnabledSetting(icon.component(context))
            } catch (_: IllegalArgumentException) {
                continue
            }
            if (state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED) return icon
        }
        return AppIcon.DEFAULT
    }

    /**
     * Switch the launcher icon to [icon]: enable its alias first (so the app never has no launcher
     * entry), then disable every other one. DONT_KILL_APP keeps the running app alive; the launcher
     * picks the change up after a few seconds.
     */
    fun apply(context: Context, icon: AppIcon) {
        val pm = context.packageManager
        val flags = PackageManager.DONT_KILL_APP
        pm.setComponentEnabledSetting(
            icon.component(context),
            // The default alias is enabled in the manifest: return it to "default" rather than pinning it.
            if (icon == AppIcon.DEFAULT) PackageManager.COMPONENT_ENABLED_STATE_DEFAULT
            else PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
            flags,
        )
        for (other in AppIcon.entries) {
            if (other == icon) continue
            pm.setComponentEnabledSetting(
                other.component(context),
                if (other == AppIcon.DEFAULT) PackageManager.COMPONENT_ENABLED_STATE_DISABLED
                else PackageManager.COMPONENT_ENABLED_STATE_DEFAULT,
                flags,
            )
        }
    }
}
