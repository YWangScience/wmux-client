package io.github.wmuxandroid.ui

import androidx.compose.material3.windowsizeclass.WindowSizeClass
import androidx.compose.material3.windowsizeclass.WindowWidthSizeClass
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import io.github.wmuxandroid.WmuxApp
import io.github.wmuxandroid.ui.computers.ComputersScreen
import io.github.wmuxandroid.ui.fleet.FleetRoute
import io.github.wmuxandroid.ui.keys.KeysScreen
import io.github.wmuxandroid.ui.pair.PairScreen

private object Routes {
    const val COMPUTERS = "computers"
    const val PAIR = "pair?id={id}"
    const val FLEET = "fleet/{computerId}"
    const val KEYS = "keys"
    fun pair(id: String? = null) = if (id == null) "pair" else "pair?id=$id"
    fun fleet(id: String) = "fleet/$id"
}

@Composable
fun AppRoot(windowSize: WindowSizeClass) {
    val nav = rememberNavController()
    val store = (LocalContext.current.applicationContext as WmuxApp).computers
    // ≥600 dp (tablets in either orientation, unfolded foldables): list-detail.
    val wide = windowSize.widthSizeClass != WindowWidthSizeClass.Compact

    var restored by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        if (!restored) {
            restored = true
            val last = store.lastOpenedId
            when {
                last != null && store.hasToken(last) -> nav.navigate(Routes.fleet(last))
                store.computers.value.isEmpty() -> nav.navigate(Routes.pair())
            }
        }
    }

    // A tapped notification: show that computer (its Fleet selects the pane and consumes the request).
    val openRequest by OpenRequests.pending.collectAsState()
    LaunchedEffect(openRequest) {
        val r = openRequest ?: return@LaunchedEffect
        if (store.hasToken(r.computerId)) {
            restored = true
            nav.openFleet(r.computerId)
        } else {
            OpenRequests.pending.value = null
        }
    }

    NavHost(navController = nav, startDestination = Routes.COMPUTERS) {
        composable(Routes.COMPUTERS) {
            ComputersScreen(
                onOpen = { nav.openFleet(it.id) },
                onAdd = { nav.navigate(Routes.pair()) },
                onRepair = { nav.navigate(Routes.pair(it.id)) },
            )
        }
        composable(
            Routes.PAIR,
            arguments = listOf(navArgument("id") { type = NavType.StringType; nullable = true; defaultValue = null }),
        ) {
            PairScreen(
                onBack = { if (!nav.popBackStack()) nav.navigate(Routes.COMPUTERS) },
                onPaired = { id -> nav.openFleet(id) },
                onManageKeys = { nav.navigate(Routes.KEYS) },
            )
        }
        composable(Routes.KEYS) {
            KeysScreen(onBack = { nav.popBackStack() })
        }
        composable(Routes.FLEET, arguments = listOf(navArgument("computerId") { type = NavType.StringType })) {
            FleetRoute(
                wide = wide,
                onSwitchComputer = { nav.openFleet(it) },
                onManageComputers = {
                    store.lastOpenedId = null
                    if (!nav.popBackStack(Routes.COMPUTERS, inclusive = false)) nav.navigate(Routes.COMPUTERS)
                },
                onRepair = { nav.navigate(Routes.pair(it)) },
            )
        }
    }
}

/** Open a computer's Fleet, replacing whatever Fleet/pair screens are above the computer list. */
private fun NavHostController.openFleet(id: String) {
    navigate(Routes.fleet(id)) {
        popUpTo(Routes.COMPUTERS) { inclusive = false }
        launchSingleTop = true
    }
}
